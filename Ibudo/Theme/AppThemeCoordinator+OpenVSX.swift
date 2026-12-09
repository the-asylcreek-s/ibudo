import IbudoCore

extension AppThemeCoordinator {
  /// Fetches an Open VSX theme into the config's themes directory and returns its local id; the
  /// theme to pick is `installed:<id>`. Throws `ThemeError.notFound` when there is no
  /// configuration yet.
  func installOpenVSX(
    _ variant: OpenVSXVariant, client: OpenVSXThemeClient = OpenVSXThemeClient()
  ) async throws -> String {
    guard let configuration else { throw ThemeError.notFound }
    let source = InstalledThemeSource(directory: Self.installedThemesDirectory(configuration))
    return try await client.install(variant, into: source)
  }

  /// Re-fetches an installed Open VSX theme from its extension's latest version and returns its
  /// local id. Throws `ThemeError.notFound` when there is no configuration yet or the theme did
  /// not come from Open VSX.
  func updateOpenVSX(
    _ theme: InstalledTheme, client: OpenVSXThemeClient = OpenVSXThemeClient()
  ) async throws -> String {
    guard let configuration, let origin = theme.origin else { throw ThemeError.notFound }
    let source = InstalledThemeSource(directory: Self.installedThemesDirectory(configuration))
    return try await client.update(origin, into: source)
  }

  /// Deletes an installed theme's file by its local id. Throws `ThemeError.notFound` when there is
  /// no configuration yet or no such theme.
  func deleteInstalled(localID: String) throws {
    guard let configuration else { throw ThemeError.notFound }
    try InstalledThemeSource(directory: Self.installedThemesDirectory(configuration))
      .remove(localID: localID)
  }

  /// Installs an Open VSX theme and applies it. Persisting the pick to the config is not done
  /// here. Throws `ThemeError.notFound` when the installed theme could not be applied.
  func applyOpenVSX(
    _ variant: OpenVSXVariant, client: OpenVSXThemeClient = OpenVSXThemeClient()
  ) async throws {
    let id = try await installOpenVSX(variant, client: client)
    guard await pick(ThemeSourceID.installed.qualify(id)) else { throw ThemeError.notFound }
  }
}
