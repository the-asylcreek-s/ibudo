import IbudoAppShell
import IbudoCore
import IbudoStorage
import IbudoTerminalRuntime

extension TerminalConfigRuntimeBridge {
  /// Post-recursive overrides derived from the app's effective appearance: fonts, then theme colours.
  /// The user's own Ghostty colours write nothing, so Ghostty's values stay.
  func appearanceOverrides() -> [TerminalConfigOverride] {
    var overrides = TerminalConfigOverride.fontOverrides(FontState.shared.fonts.terminal)
    let theme = ThemeState.shared
    if theme.writesTerminalOverrides {
      overrides += TerminalConfigOverride.themeOverrides(theme.theme.terminal)
    }
    return overrides
  }

  /// Ghostty's own font from the imported config only. The final config is never read: after
  /// injection it would report our own font.
  func ghosttyFontDefaults(configuration: ConfigurationBootstrapResult) -> GhosttyFontDefaults? {
    var diagnostics: [TerminalConfigDiagnostic] = []
    let importedPath = importedGhosttyConfigPath(for: configuration.config, diagnostics: &diagnostics)
    let layer = renderer.render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: importedPath,
        shouldReadImportedGhosttyConfig: importedPath != nil)
    ).preRecursiveContents
    guard
      let resolved = GhosttyTerminalRuntimeAdapter.resolveHostConfiguration(
        for: EffectiveTerminalConfiguration(
          contents: layer, fingerprint: "ghostty-fonts", layerNames: ["ibudo_defaults"])),
      let families = resolved.fontFamily, let size = resolved.fontSize
    else { return nil }
    return GhosttyFontDefaults(families: families, size: size)
  }

  /// The colours of the user's own Ghostty config alone, before theme overrides. Nil when no Ghostty
  /// config is imported, so the probe costs nothing for users without one.
  func ghosttyColors(configuration: ConfigurationBootstrapResult) -> ResolvedTerminalColors? {
    var diagnostics: [TerminalConfigDiagnostic] = []
    guard let importedPath = importedGhosttyConfigPath(for: configuration.config, diagnostics: &diagnostics)
    else { return nil }
    let layer = renderer.render(
      TerminalConfigSandwichRequest(
        importedGhosttyConfigPath: importedPath, shouldReadImportedGhosttyConfig: true)
    ).preRecursiveContents
    return GhosttyTerminalRuntimeAdapter.resolveColors(
      for: EffectiveTerminalConfiguration(
        contents: layer, fingerprint: "ghostty-colors", layerNames: ["ibudo_defaults"]))
  }
}
