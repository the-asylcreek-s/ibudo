import Foundation
import IbudoCore
import IbudoDiagnostics

struct TerminalContextTraceRecorder {
  private let runtimeTraceRecorder: RuntimeTraceRecorder

  init(runtimeTraceRecorder: RuntimeTraceRecorder) {
    self.runtimeTraceRecorder = runtimeTraceRecorder
  }

  func record(_ context: ResolvedTerminalContextSnapshot) {
    let span = runtimeTraceRecorder.startSpan(
      name: "terminal.context.resolve",
      category: .diagnostics,
      attributes: identityAttributes(context)
    )
    span.addEvent(
      name: "terminal.context.resolved",
      attributes: resolvedAttributes(context)
    )
    for provider in providers(context) {
      span.addEvent(
        name: eventName(for: provider, selectedKind: providerKind(for: context.cwdSource)),
        attributes: providerAttributes(provider, selectedKind: providerKind(for: context.cwdSource))
      )
    }
    span.finish(status: .succeeded)
  }

  private func identityAttributes(
    _ context: ResolvedTerminalContextSnapshot
  ) -> [String: RuntimeTraceAttributeValue] {
    [
      "workspace.id": .string(bound(context.workspaceID.rawValue)),
      "workspace_tab.id": .string(bound(context.workspaceTabID.rawValue)),
      "pane.id": .string(bound(context.paneContentID.rawValue)),
      "pane.kind": .string(context.paneKind.rawValue),
    ]
  }

  private func resolvedAttributes(
    _ context: ResolvedTerminalContextSnapshot
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "cwd.source": .string(context.cwdSource.rawValue),
      "cwd.local.resolved": .bool(context.localCWD != nil),
      "cwd.remote.resolved": .bool(context.remoteCWD != nil),
      "provider.count": .number(Double(context.providerStatuses.count)),
      "capability.count": .number(Double(context.capabilities.count)),
    ]
    if let providerGeneration = context.providerGeneration {
      attributes["provider.generation"] = .number(Double(providerGeneration))
    }
    addCapabilities(context.capabilities, to: &attributes)
    addDiagnosticCode(context.unavailableReasons, to: &attributes)
    return attributes
  }

  private func providerAttributes(
    _ provider: ProviderTraceSnapshot,
    selectedKind: TerminalContextProviderKind?
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "provider.kind": .string(provider.kind.rawValue),
      "provider.status": .string(provider.status.rawValue),
      "provider.selected": .bool(provider.kind == selectedKind),
    ]
    addCapabilities(provider.capabilities, to: &attributes)
    addDiagnosticCode(provider.unavailableReasons, to: &attributes)
    if provider.kind != selectedKind && provider.status == .available {
      attributes["diagnostic.code"] = .string("provider_not_selected")
    }
    return attributes
  }

  private func eventName(
    for provider: ProviderTraceSnapshot,
    selectedKind: TerminalContextProviderKind?
  ) -> String {
    if provider.kind == selectedKind {
      return "terminal.context.provider_selected"
    }
    switch provider.status {
    case .stale:
      if provider.kind == .nvimPlugin {
        return "terminal.context.nvim.stale"
      }
      return "terminal.context.provider_stale"
    case .invalid:
      return "terminal.context.provider_invalid"
    case .available, .unavailable, .notRegistered, .notApplicable:
      return "terminal.context.provider_skipped"
    }
  }

  private func providers(_ context: ResolvedTerminalContextSnapshot) -> [ProviderTraceSnapshot] {
    [toolProvider(.nvimPlugin, in: context), toolProvider(.tmux, in: context)] + [
      ProviderTraceSnapshot(
        kind: .shell,
        status: context.shell.status,
        capabilities: context.shell.capabilities,
        unavailableReasons: context.shell.unavailableReasons
      ),
      ProviderTraceSnapshot(
        kind: .requestedCWD,
        status: context.requestedCWD.status,
        capabilities: context.requestedCWD.capabilities,
        unavailableReasons: context.requestedCWD.unavailableReasons
      ),
      ProviderTraceSnapshot(
        kind: .ssh,
        status: context.ssh.status,
        capabilities: context.ssh.capabilities,
        unavailableReasons: context.ssh.unavailableReasons
      ),
    ]
  }

  /// Server-discovered tools carry only a status; a stale lease is their one unavailable reason.
  private func toolProvider(
    _ kind: TerminalContextProviderKind, in context: ResolvedTerminalContextSnapshot
  ) -> ProviderTraceSnapshot {
    let status = context.providerStatuses.first { $0.kind == kind }?.status ?? .notRegistered
    return ProviderTraceSnapshot(
      kind: kind, status: status, capabilities: [],
      unavailableReasons: status == .stale ? [.staleContext] : [])
  }

  private func providerKind(
    for source: TerminalContextCWDSource
  ) -> TerminalContextProviderKind? {
    switch source {
    case .nvimPlugin:
      return .nvimPlugin
    case .tmuxActivePane:
      return .tmux
    case .shellReported:
      return .shell
    case .requested:
      return .requestedCWD
    case .sshRemote:
      return .ssh
    case .none:
      return nil
    }
  }

  private func addCapabilities(
    _ capabilities: [TerminalContextCapability],
    to attributes: inout [String: RuntimeTraceAttributeValue]
  ) {
    for (index, capability) in capabilities.prefix(4).enumerated() {
      attributes["provider.capability.\(index)"] = .string(capability.rawValue)
    }
  }

  private func addDiagnosticCode(
    _ reasons: [TerminalContextUnavailableReason],
    to attributes: inout [String: RuntimeTraceAttributeValue]
  ) {
    if let reason = reasons.first {
      attributes["diagnostic.code"] = .string(reason.rawValue)
    }
  }

  private func bound(_ value: String) -> String {
    String(value.prefix(128))
  }
}

private struct ProviderTraceSnapshot {
  let kind: TerminalContextProviderKind
  let status: TerminalContextProviderStatus
  let capabilities: [TerminalContextCapability]
  let unavailableReasons: [TerminalContextUnavailableReason]
}
