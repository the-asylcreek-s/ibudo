import IbudoCore

extension AppThemeCoordinator {
  /// Installs an Open VSX theme into the config's themes directory and applies it. Persisting the
  /// pick to the config is not done here. Throws `ThemeError.notFound` when there is no
  /// configuration yet or the installed theme could not be applied.
  func applyOpenVSX(
    _ variant: OpenVSXVariant, client: OpenVSXThemeClient = OpenVSXThemeClient()
  ) async throws {
    guard let configuration else { throw ThemeError.notFound }
    let source = InstalledThemeSource(directory: Self.installedThemesDirectory(configuration))
    let id = try await client.install(variant, into: source)
    guard await pick(ThemeSourceID.installed.qualify(id)) else { throw ThemeError.notFound }
  }
}
