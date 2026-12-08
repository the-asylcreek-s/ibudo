import IbudoAppShell
import IbudoCore
import IbudoStorage
import IbudoTerminalRuntime

extension TerminalConfigRuntimeBridge {
  /// Post-recursive overrides derived from the app's effective appearance. IBD-505 appends colours.
  func appearanceOverrides() -> [TerminalConfigOverride] {
    TerminalConfigOverride.fontOverrides(FontState.shared.fonts.terminal)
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
}
