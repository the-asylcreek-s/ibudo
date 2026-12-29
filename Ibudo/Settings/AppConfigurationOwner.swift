import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoStorage
import IbudoTerminalRuntime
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
  var didReload: ((ConfigurationBootstrapResult) -> Void)?
  /// Runs as each pass starts, before it reads any file.
  var beforeRead: (() -> Void)?
  /// Bumped when a theme file changed on disk, so open theme lists rescan.
  private(set) var themeFilesRevision = 0
  var applyTerminals: ((ConfigurationBootstrapResult) -> TerminalConfigReloadSummary)?
  /// Resolves and applies the configured theme. Nil when a newer resolution superseded it.
  var resolveTheme: (@MainActor (ConfigurationBootstrapResult) async -> ThemeOutcome?)?
  private var lastPass: Task<Bool, Never>?
  private var controlRevision: (token: String, source: ConfigurationSourceSnapshot)?
  private let bootstrapper: ConfigurationBootstrapper
  private let editor: ConfigurationSourceEditor
  private let keymapEditor = KeymapSourceEditor()
  private let activityEventStore: (any ActivityEventSink)?
  private let ghosttyFonts: @MainActor (ConfigurationBootstrapResult) -> GhosttyFontDefaults?
  private var ghosttyFontDefaults: GhosttyFontDefaults?
  private var ghosttyFontsRead = false

  /// What each Typography pop-up resolves to when unset.
  var defaultFonts: ResolvedFonts {
    FontResolver.resolve(FontPreferences(), ghostty: ghosttyFontDefaults)
  }

  /// `ghosttyFonts` reads the font Ghostty would use from the user's own config only.
  init(
    configuration: ConfigurationBootstrapResult,
    activityEventStore: (any ActivityEventSink)? = nil,
    editor: ConfigurationSourceEditor = ConfigurationSourceEditor(),
    ghosttyFonts: @escaping @MainActor (ConfigurationBootstrapResult) -> GhosttyFontDefaults? = {
      _ in nil
    }
  ) {
    self.ghosttyFonts = ghosttyFonts
    current = configuration
    startup = configuration
    self.editor = editor
    self.activityEventStore = activityEventStore
    bootstrapper = ConfigurationBootstrapper(
      pathResolver: .testing(
        configRootURL: configuration.paths.configURL.deletingLastPathComponent()))
    applyAppearance()
    applyFonts(rereadGhostty: false)
  }

  func source() throws -> ConfigurationSourceSnapshot {
    try editor.read(from: current.paths.configURL)
  }

  /// Whether a reset would change anything. A setting that can be unset has no value that means the
  /// same as unset, so any value counts; the others compare with the default.
  func isChanged(_ setting: ConfigurationSetting) -> Bool {
    current.configSourcePresence.contains(setting.rawValue)
      && (setting.allowsRemoval
        || setting.value(in: current.config) != setting.value(in: .defaults))
  }

  func isPendingRestart(_ setting: ConfigurationSetting) -> Bool {
    (setting.applyTiming == .restart || setting.applyTiming == .nextLaunch)
      && setting.value(in: current.config) != setting.value(in: startup.config)
  }

  var saveFailureMessage: String {
    operationError ?? terminalApplicationError
      ?? "Saved, not applied. Review Config & Diagnostics."
  }

  /// The caller shows the message itself, so it is not shown a second time under Needs attention.
  func takeSaveFailureMessage() -> String {
    defer { operationError = nil }
    return saveFailureMessage
  }

  /// The file did not load, so the values in use are the last valid ones or the defaults.
  func isNotLoaded(_ domain: DiagnosticDomain) -> Bool {
    current.diagnostics.contains { $0.domain == domain && $0.severity != .warning }
  }

  var reloadFailureMessage: String? {
    operationError ?? terminalApplicationError
      ?? current.diagnostics.first(where: { $0.domain == .config || $0.domain == .keymap })?.summary
  }

  func previewOpacity(_ opacity: Double) {
    AppAppearanceState.shared.apply(
      opacity: opacity,
      glass: current.config.appearance.backgroundGlass.rawValue)
  }

  func cancelPreview() { applyAppearance() }

  @discardableResult
  /// Without `expected`, the change goes on top of whatever the file holds now.
  func save(
    _ setting: ConfigurationSetting, value: String?,
    expected: ConfigurationSourceSnapshot? = nil
  ) async -> Bool {
    await saveAndReload {
      let expected = try expected ?? source()
      if let value {
        _ = try editor.set(setting, value: value, expected: expected)
      } else {
        _ = try editor.reset(setting, expected: expected)
      }
    }
  }

  /// Saves a theme pick; the reload applies it.
  @discardableResult
  func saveTheme(_ pick: ThemePick, expected: ConfigurationSourceSnapshot) async -> Bool {
    guard await saveAndReload({ _ = try editor.setTheme(pick, expected: expected) }) else { return false }
    // For the theme itself, a theme that cannot load is a failure.
    guard let warning = current.diagnostics.first(where: { $0.domain == .config }) else { return true }
    operationError = "Saved, not applied. \(warning.summary)"
    return false
  }

  /// nil: `saveFailureMessage` says why.
  func saveKeymap(_ edit: KeymapEdit) async -> KeymapSave? {
    var save: KeymapSave?
    let accepted = await saveAndReload(domain: .keymap) {
      save = try keymapEditor.apply(edit, at: current.paths.keymapURL)
    }
    return accepted ? save : nil
  }

  func undoKeymap(_ save: KeymapSave) async -> Bool {
    await saveAndReload(domain: .keymap) { try keymapEditor.undo(save) }
  }

  /// `previous` is nil for a new program. A refusal is thrown, because the program's row shows it.
  func saveProgram(
    _ program: TerminalProgram, replacing previous: TerminalProgram?,
    expected: ConfigurationSourceSnapshot
  ) async throws -> Bool {
    if let previous {
      _ = try editor.updateProgram(program, from: previous, expected: expected)
    } else {
      _ = try editor.addProgram(program, expected: expected)
    }
    return await applySaved()
  }

  func removeProgram(id: String, expected: ConfigurationSourceSnapshot) async throws -> Bool {
    _ = try editor.removeProgram(id: id, expected: expected)
    guard await applySaved() else { return false }
    let keys = current.keymap.bindingEntries.filter {
      $0.value.actionID == "program.open" && $0.value.payload["program"] == .string(id)
    }
    // The program is gone either way. A keymap that did not load can't be edited, and Settings
    // already says so; any other failure shows on its own.
    if !keys.isEmpty, !isNotLoaded(.keymap) {
      _ = await saveKeymap(KeymapEdit(removing: keys))
    }
    return true
  }

  private func saveAndReload(
    domain: DiagnosticDomain = .config, _ write: () throws -> Void
  ) async -> Bool {
    do {
      try write()
    } catch {
      fail(error.localizedDescription, code: "settings_save_failed")
      applyAppearance()
      return false
    }
    return await applySaved(domain)
  }

  private func applySaved(_ domain: DiagnosticDomain = .config) async -> Bool {
    let reloaded = await reloadFiles(retryPendingTerminals: false)
    // Problems in the other file and warnings show in the diagnostics but are independent of the
    // saved change. So is an earlier terminal failure when only the keymap was saved.
    let error = current.diagnostics.first { $0.domain == domain && $0.severity == .error }
    let terminalsFailed = domain == .config && terminalApplicationPending
    let accepted = reloaded || (operationError == nil && !terminalsFailed && error == nil)
    // A failed terminal reload has its own message in terminalApplicationError.
    let reason = operationError ?? error?.summary
    if !accepted, let reason { operationError = "Saved, not applied. \(reason)" }
    return accepted
  }

  var settingsAction: AsyncActionHandler {
    { [self] request, _, _, _ in
      guard case .string(let key)? = request.payload["setting"],
        let setting = ConfigurationSetting(rawValue: key),
        let snapshot = try? source(), snapshot.loadResult.state == .loaded
      else {
        return Self.controlError("settings_source_unavailable", "Setting or source is unavailable.")
      }
      if request.id != "settings.get" {
        guard case .string(let expected)? = request.payload["expected_revision"],
          let controlRevision, controlRevision.token == expected, controlRevision.source == snapshot
        else {
          return Self.controlError(
            "settings_stale_revision", "Settings source changed. Read it again.")
        }
        let value: String?
        if request.id == "settings.set" {
          guard let typedValue = Self.fieldText(setting, value: request.payload["value"]) else {
            return Self.controlError(
              "invalid_payload", "Value has the wrong type for this setting.")
          }
          value = typedValue
        } else {
          value = nil
        }
        guard await save(setting, value: value, expected: snapshot) else {
          return Self.controlError(
            "settings_save_failed", operationError ?? terminalApplicationError ?? "Setting could not be applied.")
        }
      }
      guard let updated = try? source() else {
        return Self.controlError("settings_source_unavailable", "Settings source is unavailable.")
      }
      return .succeeded(
        ActionDispatchReceipt(actionID: request.id, details: controlBody(setting, updated)))
    }
  }

  private func controlBody(
    _ setting: ConfigurationSetting, _ source: ConfigurationSourceSnapshot
  ) -> [String: LocalControlJSONValue] {
    if controlRevision?.source != source {
      controlRevision = (UUID().uuidString, source)
    }
    let raw = setting.value(in: source.loadResult.config)
    let value: LocalControlJSONValue
    switch setting.controlKind {
    case .toggle: value = .bool(raw == "true")
    case .number, .opacity, .points: value = Double(raw).map(LocalControlJSONValue.number) ?? .null
    case .text, .choice, .folder: value = .string(raw)
    case .names: value = .array(ConfigurationSetting.names(in: raw).map { .string($0) })
    }
    return [
      "setting": .string(setting.rawValue), "value": value,
      "revision": controlRevision.map { .string($0.token) } ?? .null,
      "explicit": .bool(source.loadResult.sourcePresence.contains(setting.rawValue)),
      "pending_restart": .bool(isPendingRestart(setting)),
    ]
  }

  private static func fieldText(_ setting: ConfigurationSetting, value: ActionPayload?) -> String? {
    switch (setting.controlKind, value) {
    case (.text, .string(let text)?), (.choice, .string(let text)?),
      (.folder, .string(let text)?):
      return text
    case (.toggle, .bool(let enabled)?): return String(enabled)
    case (.number, .number(let number)?), (.opacity, .number(let number)?),
      (.points, .number(let number)?):
      guard number.isFinite else { return nil }
      if let integer = Int(exactly: number) { return String(integer) }
      return String(number)
    default: return nil
    }
  }

  private static func controlError(_ code: String, _ message: String) -> ActionDispatchResult {
    .unavailable(ActionUnavailable(reason: message, diagnosticCode: code))
  }

  /// The one reload pass every trigger runs. Passes run one after another, so a pass never reads
  /// files or caches a later one is about to change. A forced pass also reloads the terminals, which
  /// is how Ghostty-only file edits are picked up.
  @discardableResult
  func reloadFiles(forceTerminalReload: Bool = false, retryPendingTerminals: Bool = true) async
    -> Bool
  {
    let previousPass = lastPass
    let pass = Task { [self] in
      _ = await previousPass?.value
      return await runPass(force: forceTerminalReload, retryPending: retryPendingTerminals)
    }
    lastPass = pass
    return await pass.value
  }

  /// A watched file changed on disk. Ghostty's `theme =` reads its theme file when the config
  /// loads, so a theme file edit re-reads the Ghostty config too.
  func filesChangedOnDisk(themes: Bool, ghostty: Bool) async {
    if themes { themeFilesRevision += 1 }
    await reloadFiles(forceTerminalReload: ghostty || themes, retryPendingTerminals: false)
  }

  private func runPass(force: Bool, retryPending: Bool) async -> Bool {
    beforeRead?()
    let previous = current
    do {
      current = try bootstrapper.reload(previousValid: current)
    } catch {
      fail("Reload failed: \(error.localizedDescription)", code: "settings_reload_failed")
      applyAppearance()
      return false
    }
    revision += 1
    operationError = nil
    let loaderOK = !current.diagnostics.contains { $0.domain == .config || $0.domain == .keymap }
    let retrying = retryPending && terminalApplicationPending
    let rereadGhostty = force || retrying || previous.config.ghostty != current.config.ghostty
    if rereadGhostty { GhosttyTerminalRuntimeAdapter.invalidateResolvedConfigurationCache() }
    applyAppearance()
    applyFonts(rereadGhostty: rereadGhostty)
    // The theme depends on the Ghostty config and theme files as well as on TOML, and its
    // diagnostic is rebuilt with each reload.
    let theme = await resolveTheme?(current)
    if let theme { setThemeDiagnostic(theme.diagnostic) }
    let terminalSettingChanged = ConfigurationSetting.allCases.filter {
      $0.applyTiming == .terminalReload
    }
    .contains { setting in
      setting.value(in: previous.config) != setting.value(in: current.config)
        || previous.configSourcePresence.contains(setting.rawValue)
          != current.configSourcePresence.contains(setting.rawValue)
    }
    let reloadTerminals =
      terminalSettingChanged || force || retrying || theme?.changed == true
    if reloadTerminals { applyToTerminals() }
    didReload?(current)
    if !current.diagnostics.isEmpty {
      recordFailure(code: "settings_reload_source_diagnostics")
    }
    return loaderOK && !(reloadTerminals && terminalApplicationPending)
  }

  /// Reloads the terminals after a theme change made outside a reload pass.
  func reloadTerminalsForTheme() { applyToTerminals() }

  private func applyToTerminals() {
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

  func createDefault(_ file: ConfigurationTemplateFile) async {
    do {
      try editor.createDefaultFile(
        file, at: file == .config ? current.paths.configURL : current.paths.keymapURL)
      await reloadFiles()
    } catch { fail(error.localizedDescription, code: "settings_create_failed") }
  }

  func reportOpenFailure() {
    fail(
      "Unable to open the file. Choose another application with the arrow next to the button, or copy its path.",
      code: "settings_open_failed")
  }

  private func applyAppearance() {
    AppAppearanceState.shared.apply(
      opacity: current.config.appearance.backgroundOpacity,
      glass: current.config.appearance.backgroundGlass.rawValue)
    BottomBarPreferences.shared.apply(
      floating: current.config.appearance.bottomBar == .floating,
      pinnedSidebar: current.config.appearance.bottomBarPinnedSidebar,
      fadedOpacity: current.config.appearance.bottomBarFadedOpacity)
    PaneTabsPreference.shared.apply(
      glass: current.config.appearance.paneTabs == .glass,
      unfocusedDimming: current.config.appearance.unfocusedSplitDimming)
    FloatingPanePreference.shared.apply(
      blur: current.config.appearance.floatingPaneBlur,
      shadow: current.config.appearance.floatingPaneShadow)
    SidebarPreference.shared.apply(width: current.config.appearance.sidebarWidth)
    GitAuthorPhotosPreference.shared.apply(showsAuthorPhotos: current.config.git.showAuthorPhotos)
  }

  /// Ghostty is re-read only at launch, on a forced reload, or when `ghostty.*` changed.
  private func applyFonts(rereadGhostty: Bool) {
    if rereadGhostty || !ghosttyFontsRead {
      ghosttyFontDefaults = ghosttyFonts(current)
      ghosttyFontsRead = true
    }
    FontState.shared.apply(
      FontResolver.resolve(current.config.appearance.fontPreferences, ghostty: ghosttyFontDefaults))
  }

  /// Shows why the configured theme is not in use next to the other config diagnostics.
  func setThemeDiagnostic(_ summary: String?) {
    let location = "appearance.theme"
    // The loader reports an invalid `theme` at the same location as an error; keep that one.
    var diagnostics = current.diagnostics.filter {
      !($0.location == location && $0.severity == .warning)
    }
    if let summary {
      diagnostics.append(
        ConfigurationDiagnostic(
          domain: .config, severity: .warning, recovery: .needsUserAction,
          sourcePath: current.paths.configURL.path, location: location, summary: summary))
    }
    guard diagnostics != current.diagnostics else { return }
    current = current.replacingDiagnostics(diagnostics)
    if summary != nil { recordFailure(code: "settings_theme_unavailable") }
  }

  private func fail(_ message: String, code: String) {
    operationError = message
    recordFailure(code: code)
  }

  private func recordFailure(code: String) {
    try? activityEventStore?.submit(
      ActivityEventDraft(
        category: .config,
        eventType: "settings.configuration", severity: .error, status: .failed,
        summary: "Settings operation needs attention", diagnosticCode: code,
        recovery: .needsUserAction,
        metadata: [
          "display_name": .string(current.paths.configURL.deletingLastPathComponent().path)
        ]))
  }
}
