import Foundation
import IbudoAppShell
import IbudoCore
import IbudoStorage
import Observation

/// Serializes app-owned writes and retains the independent last-valid loader results.
@MainActor @Observable
final class AppConfigurationOwner {
  private(set) var current: ConfigurationBootstrapResult
  let startup: ConfigurationBootstrapResult
  private(set) var operationError: String?
  private(set) var terminalApplicationError: String?
  private(set) var terminalApplicationPending = false
  private(set) var terminalSummary: TerminalConfigReloadSummary?
  private(set) var revision = 0
  var applyTerminals: ((ConfigurationBootstrapResult) -> TerminalConfigReloadSummary)?
  private let bootstrapper: ConfigurationBootstrapper
  private let editor: ConfigurationSourceEditor
  private let activityEventStore: ActivityEventStore?

  init(
    configuration: ConfigurationBootstrapResult,
    activityEventStore: ActivityEventStore? = nil,
    editor: ConfigurationSourceEditor = ConfigurationSourceEditor()
  ) {
    current = configuration
    startup = configuration
    self.editor = editor
    self.activityEventStore = activityEventStore
    bootstrapper = ConfigurationBootstrapper(
      pathResolver: .testing(
        configRootURL: configuration.paths.configURL.deletingLastPathComponent()))
    applyAppearance()
  }

  func source() throws -> ConfigurationSourceSnapshot {
    try editor.read(from: current.paths.configURL)
  }

  func isPendingRestart(_ setting: ConfigurationSetting) -> Bool {
    (setting.applyTiming == .restart || setting.applyTiming == .nextLaunch)
      && setting.value(in: current.config) != setting.value(in: startup.config)
  }

  var reloadFailureMessage: String? {
    operationError ?? terminalApplicationError
      ?? current.diagnostics.first(where: { $0.domain == .config })?.summary
  }

  var keymapPendingRestart: Bool { current.keymap != startup.keymap }

  func previewOpacity(_ opacity: Double) {
    AppAppearanceState.shared.apply(
      opacity: opacity,
      glass: current.config.appearance.backgroundGlass.rawValue)
  }

  func cancelPreview() { applyAppearance() }

  @discardableResult
  func save(
    _ setting: ConfigurationSetting, value: String?,
    expected: ConfigurationSourceSnapshot
  ) -> Bool {
    do {
      if let value {
        _ = try editor.set(setting, value: value, expected: expected)
      } else {
        _ = try editor.remove(setting, expected: expected)
      }
      let accepted = reloadFiles(retryPendingTerminals: false)
      if !accepted {
        operationError = "Saved, not applied. \(operationError ?? "Review source diagnostics.")"
      }
      return accepted
    } catch {
      fail(error.localizedDescription, code: "settings_save_failed")
      applyAppearance()
      return false
    }
  }

  /// Explicit terminal reload also refreshes Ghostty-only changes, even when TOML is unchanged.
  @discardableResult
  func reloadFiles(forceTerminalReload: Bool = false, retryPendingTerminals: Bool = true) -> Bool {
    do {
      let previous = current
      current = try bootstrapper.reload(previousValid: current)
      revision += 1
      operationError = nil
      applyAppearance()
      let terminalChanged = ConfigurationSetting.allCases.filter {
        $0.applyTiming == .terminalReload
      }
      .contains { setting in
        setting.value(in: previous.config) != setting.value(in: current.config)
          || previous.configSourcePresence.contains(setting.rawValue)
            != current.configSourcePresence.contains(setting.rawValue)
      }
      let reloadTerminals =
        terminalChanged || forceTerminalReload
        || (retryPendingTerminals && terminalApplicationPending)
      if reloadTerminals {
        terminalSummary = applyTerminals?(current)
        terminalApplicationPending = (terminalSummary?.failedCount ?? 0) > 0
        if terminalApplicationPending {
          terminalApplicationError =
            "Saved, not applied to \(terminalSummary?.failedCount ?? 0) terminal(s). Working terminals were preserved. Reload Files to retry."
          recordFailure(code: "settings_terminal_apply_failed")
        } else {
          terminalApplicationError = nil
        }
      }
      if !current.diagnostics.isEmpty {
        recordFailure(code: "settings_reload_source_diagnostics")
      }
      return current.diagnostics.filter { $0.domain == .config }.isEmpty
        && !(reloadTerminals && terminalApplicationPending)
    } catch {
      fail("Reload failed: \(error.localizedDescription)", code: "settings_reload_failed")
      applyAppearance()
      return false
    }
  }

  func createDefault(_ file: ConfigurationTemplateFile) {
    do {
      try editor.createDefaultFile(
        file, at: file == .config ? current.paths.configURL : current.paths.keymapURL)
      reloadFiles()
    } catch { fail(error.localizedDescription, code: "settings_create_failed") }
  }

  func reportOpenFailure() {
    fail(
      "Unable to open the source. Choose an editor from the Open menu, or copy its path.",
      code: "settings_open_failed")
  }

  private func applyAppearance() {
    AppAppearanceState.shared.apply(
      opacity: current.config.appearance.backgroundOpacity,
      glass: current.config.appearance.backgroundGlass.rawValue)
  }

  private func fail(_ message: String, code: String) {
    operationError = message
    recordFailure(code: code)
  }

  private func recordFailure(code: String) {
    _ = try? activityEventStore?.append(
      ActivityEventDraft(
        category: .config,
        eventType: "settings.configuration", severity: .error, status: .failed,
        summary: "Settings operation needs attention", diagnosticCode: code,
        recovery: .needsUserAction,
        metadata: ["display_name": .string(current.paths.configURL.deletingLastPathComponent().path)]))
  }
}
