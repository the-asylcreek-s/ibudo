import IbudoCore
import IbudoStorage

/// What the Settings theme list shows, by source.
struct ThemeListing: Equatable, Sendable {
  var installed: [InstalledTheme] = []
  var bundled: [ThemeSummary] = []
  var ghostty: [ThemeSummary] = []
  /// Under the Default row: what the default chain resolves to now.
  var defaultSummary = ""
}

extension AppThemeCoordinator {
  /// The qualified id of the picked theme, or nil while the default chain is in use.
  var activeThemeID: String? {
    guard let resolution, resolution.origin == .picked else { return nil }
    return resolution.qualifiedID
  }

  /// Lists every theme off the main actor. The built-ins (about 900 from Ghostty) are parsed once
  /// per process; the user's theme files are read on each call.
  func listThemes() async -> ThemeListing {
    guard let configuration else { return ThemeListing() }
    let catalog = catalog(configuration)
    var listing = await Task.detached {
      var listing = ThemeListing()
      for source in catalog.sources {
        if let installed = source as? InstalledThemeSource {
          listing.installed = (try? installed.installed()) ?? []
          continue
        }
        let summaries = (try? await source.list()) ?? []
        switch source.id {
        case .bundled: listing.bundled = summaries
        // The user's files and the built-in ones read as one alphabetical list.
        case .ghostty:
          listing.ghostty = summaries.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
          }
        default: break
        }
      }
      return listing
    }.value
    listing.defaultSummary = await defaultSummary(configuration, catalog: catalog)
    return listing
  }

  /// The same chain `resolveAndApply` runs, with nothing picked.
  private func defaultSummary(
    _ configuration: ConfigurationBootstrapResult, catalog: ThemeCatalog
  ) async -> String {
    let ghosttyColors = ghosttyColors
    let ghosttyDefaults = ghosttyDefaults
    let resolved = await DefaultThemeResolver.resolve(
      picked: nil, catalog: catalog,
      ghostty: { await ghosttyColors(configuration) },
      ghosttyDefaults: { await ghosttyDefaults() },
      system: systemAppearance())
    return DefaultThemeResolver.summary(for: resolved)
  }
}
