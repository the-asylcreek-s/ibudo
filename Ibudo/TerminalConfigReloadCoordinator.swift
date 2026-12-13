import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
struct TerminalConfigReloadSummary: Equatable {
  var appliedCount: Int = 0
  var unchangedCount: Int = 0
  var skippedCount: Int = 0
  var failedCount: Int = 0
  var failureDiagnosticCode: String?
}

/// A connected remote server's terminals, reloaded alongside the local ones.
@MainActor
struct ForwardedTerminalReloadTarget {
  let stores: [WorkspaceTabStore]
  let registry: TerminalRuntimeRegistry
}

@MainActor
final class TerminalConfigReloadCoordinator {
  private let allStoreProvider: () -> [WorkspaceTabStore]
  private let forwardedTargets: () -> [ForwardedTerminalReloadTarget]
  private let registry: TerminalRuntimeRegistry
  private let bridge: TerminalConfigRuntimeBridge
  private let activityEventStore: (any ActivityEventSink)?

  convenience init(
    store: WorkspaceTabStore,
    registry: TerminalRuntimeRegistry,
    bridge: TerminalConfigRuntimeBridge = TerminalConfigRuntimeBridge(),
    activityEventStore: (any ActivityEventSink)? = nil
  ) {
    self.init(
      storeProvider: { store },
      allStoreProvider: { [store] },
      registry: registry,
      bridge: bridge,
      activityEventStore: activityEventStore
    )
  }

  init(
    storeProvider: @escaping () -> WorkspaceTabStore,
    allStoreProvider: (() -> [WorkspaceTabStore])? = nil,
    registry: TerminalRuntimeRegistry,
    forwardedTargets: @escaping () -> [ForwardedTerminalReloadTarget] = { [] },
    bridge: TerminalConfigRuntimeBridge = TerminalConfigRuntimeBridge(),
    activityEventStore: (any ActivityEventSink)? = nil
  ) {
    self.allStoreProvider = allStoreProvider ?? { [storeProvider()] }
    self.forwardedTargets = forwardedTargets
    self.registry = registry
    self.bridge = bridge
    self.activityEventStore = activityEventStore
  }

  func reload(configuration: ConfigurationBootstrapResult?) -> TerminalConfigReloadSummary {
    var summary = TerminalConfigReloadSummary()
    // Imported files may have changed, so nothing resolved from them before is trustworthy.
    GhosttyTerminalRuntimeAdapter.invalidateResolvedConfigurationCache()
    reload(
      stores: allStoreProvider(), registry: registry, forwarded: false,
      configuration: configuration, summary: &summary)
    for target in forwardedTargets() {
      reload(
        stores: target.stores, registry: target.registry, forwarded: true,
        configuration: configuration, summary: &summary)
    }
    recordActivity(summary)
    recordImportWarning(configuration: configuration)
    return summary
  }

  private func reload(
    stores: [WorkspaceTabStore],
    registry: TerminalRuntimeRegistry,
    forwarded: Bool,
    configuration: ConfigurationBootstrapResult?,
    summary: inout TerminalConfigReloadSummary
  ) {
    for (tab, pane) in terminalPanes(in: stores) {
      // Forwarded panes are prepared with an empty environment.
      let environment =
        forwarded ? [:] : TerminalRuntimeBootstrap.terminalEnvironment(for: pane, in: tab.id)
      let effective = bridge.resolve(
        paneContent: pane,
        environment: environment,
        configuration: configuration
      )
      if let diagnostic = blockingReloadDiagnostic(in: effective) {
        record(
          .failed(
            TerminalConfigReloadFailure(
              paneContentID: pane.id,
              diagnosticCode: diagnostic.diagnosticCode,
              message: diagnostic.message
            )),
          summary: &summary
        )
        continue
      }
      let result = registry.reloadConfiguration(effective, for: pane.id, source: .explicitAction)
      record(result, summary: &summary)
    }
  }

  private func terminalPanes(
    in stores: [WorkspaceTabStore]
  ) -> [(WorkspaceTabRecord, PaneContentRecord)] {
    var panes: [(WorkspaceTabRecord, PaneContentRecord)] = []
    var seenPaneIDs: Set<PaneContentID> = []
    for store in stores {
      for tab in store.tabs {
        for pane in tab.paneContents where pane.kind == .terminal {
          guard seenPaneIDs.insert(pane.id).inserted else {
            continue
          }
          panes.append((tab, pane))
        }
      }
    }
    return panes
  }

  private func blockingReloadDiagnostic(
    in configuration: EffectiveTerminalConfiguration
  ) -> TerminalConfigDiagnostic? {
    configuration.diagnostics.first {
      Self.blockingReloadDiagnosticCodes.contains($0.diagnosticCode)
    }
  }

  private static let blockingReloadDiagnosticCodes: Set<String> = [
    "terminal_config_import_unreadable"
  ]

  private func record(
    _ result: TerminalConfigReloadResult,
    summary: inout TerminalConfigReloadSummary
  ) {
    switch result {
    case .applied:
      summary.appliedCount += 1
    case .unchanged:
      summary.unchangedCount += 1
    case .skipped:
      summary.skippedCount += 1
    case .failed(let failure):
      summary.failedCount += 1
      if summary.failureDiagnosticCode == nil {
        summary.failureDiagnosticCode = failure.diagnosticCode
      }
    }
  }

  private func recordImportWarning(configuration: ConfigurationBootstrapResult?) {
    guard let activityEventStore,
      let draft = bridge.importWarningActivity(configuration: configuration)
    else { return }
    try? activityEventStore.submit(draft)
  }

  private func recordActivity(_ summary: TerminalConfigReloadSummary) {
    guard let activityEventStore else { return }
    guard summary.failedCount > 0 || summary.appliedCount > 0 else { return }

    let failed = summary.failedCount > 0
    try? activityEventStore.submit(
      ActivityEventDraft(
        category: .terminal,
        eventType: "terminal.config.reload",
        severity: failed ? .error : .info,
        status: failed ? .failed : .succeeded,
        summary: "Terminal config reload finished",
        diagnosticCode: failed
          ? summary.failureDiagnosticCode ?? "terminal_config_runtime_rejected"
          : "terminal_config_reload_succeeded",
        recovery: failed ? .needsUserAction : nil
      )
    )
  }
}

@MainActor
final class TerminalConfigReloadConfigurationProvider {
  private var current: ConfigurationBootstrapResult?
  private let bootstrapper: ConfigurationBootstrapper
  let owner: AppConfigurationOwner?

  init(
    configuration: ConfigurationBootstrapResult?,
    bootstrapper: ConfigurationBootstrapper? = nil,
    owner: AppConfigurationOwner? = nil
  ) {
    self.current = configuration
    self.owner = owner
    self.bootstrapper = bootstrapper ?? Self.bootstrapper(for: configuration)
  }

  func configurationForReload() throws -> ConfigurationBootstrapResult? {
    if let owner {
      owner.reloadFiles()
      return owner.current
    }
    guard let current else { return nil }

    let reloaded = try bootstrapper.reload(previousValid: current)
    self.current = reloaded
    return reloaded
  }

  private static func bootstrapper(
    for configuration: ConfigurationBootstrapResult?
  ) -> ConfigurationBootstrapper {
    guard let configuration else {
      return ConfigurationBootstrapper(pathResolver: .production())
    }

    return ConfigurationBootstrapper(
      pathResolver: .testing(
        configRootURL: configuration.paths.configURL.deletingLastPathComponent()
      )
    )
  }
}

extension TerminalConfigActionHandlers {
  @MainActor
  static func reloadBacked(
    _ coordinator: TerminalConfigReloadCoordinator,
    configuration: ConfigurationBootstrapResult?
  ) -> TerminalConfigActionHandlers {
    reloadBacked(
      coordinator,
      configurationProvider: TerminalConfigReloadConfigurationProvider(
        configuration: configuration
      )
    )
  }

  @MainActor
  static func reloadBacked(
    _ coordinator: TerminalConfigReloadCoordinator,
    configurationProvider: TerminalConfigReloadConfigurationProvider
  ) -> TerminalConfigActionHandlers {
    TerminalConfigActionHandlers(
      settings: configurationProvider.owner?.settingsAction,
      reloadConfig: { _ in
        guard Thread.isMainThread else {
          return .failed(
            ActionDispatchFailure(
              message: "Terminal config reload must run on the main actor.",
              diagnostic: ActionDispatchDiagnostic(
                actionID: "terminal.reload_config",
                domain: .terminal,
                severity: .error,
                recovery: .retryable,
                message: "Terminal config reload must run on the main actor.",
                diagnosticCode: "terminal_config_reload_off_main_thread"
              )
            ))
        }
        return MainActor.assumeIsolated {
          if let owner = configurationProvider.owner {
            guard owner.reloadFiles(forceTerminalReload: true) else {
              return reloadFailure(
                owner.reloadFailureMessage ?? "Unable to reload terminal configuration.",
                code: owner.operationError == nil && owner.terminalApplicationError != nil
                  ? owner.terminalSummary?.failureDiagnosticCode : nil
              )
            }
          } else {
            do {
              let configuration = try configurationProvider.configurationForReload()
              let summary = coordinator.reload(configuration: configuration)
              if let diagnostic = configuration?.diagnostics.first(where: { $0.domain == .config })
              {
                return reloadFailure(diagnostic.summary)
              }
              if summary.failedCount > 0 {
                return reloadFailure(
                  "Could not apply configuration to \(summary.failedCount) terminal(s).",
                  code: summary.failureDiagnosticCode
                )
              }
            } catch {
              return reloadFailure(
                "Unable to reload terminal configuration: \(error.localizedDescription)")
            }
          }
          return .succeeded(ActionDispatchReceipt(actionID: "terminal.reload_config"))
        }
      }
    )
  }
  private static func reloadFailure(_ message: String, code: String? = nil) -> ActionDispatchResult
  {
    .failed(
      ActionDispatchFailure(
        message: message,
        diagnostic: ActionDispatchDiagnostic(
          actionID: "terminal.reload_config",
          domain: .terminal,
          severity: .error,
          recovery: .needsUserAction,
          message: message,
          diagnosticCode: code ?? "terminal_config_reload_failed"
        )
      ))
  }

}
