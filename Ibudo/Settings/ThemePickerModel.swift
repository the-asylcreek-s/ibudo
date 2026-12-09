import IbudoCore
import IbudoStorage
import Observation

/// What the picker needs from the app, so tests can stand in for the coordinator and the config.
struct ThemePickerServices {
  var list: () async -> ThemeListing
  /// The picked theme's qualified id, or nil while the default chain is in use.
  var activeID: () -> String?
  /// Saves the pick; the reload applies it. False when the save did not go through.
  var save: (ThemePick) throws -> Bool
}

@MainActor @Observable
final class ThemePickerModel {
  enum Tab: Hashable { case installed, ghostty }

  struct Row: Identifiable, Equatable {
    let id: String
    let title: String
    var subtitle: String?
    var swatch: [ThemeColor] = []
    var appearance: ThemeDefinition.Appearance?
    let pick: ThemePick

    static let defaultID = "default"
  }

  var tab = Tab.installed
  var query = ""
  private(set) var listing = ThemeListing()
  private(set) var isLoaded = false
  private(set) var activeID: String?
  private(set) var error: String?
  @ObservationIgnored private let services: ThemePickerServices

  init(services: ThemePickerServices) {
    self.services = services
  }

  func load() async {
    listing = await services.list()
    isLoaded = true
    refreshActive()
  }

  func refreshActive() { activeID = services.activeID() }

  var rows: [Row] {
    let rows =
      switch tab {
      case .installed: installedRows
      case .ghostty: listing.ghostty.map { Self.row($0, pick: .ghostty($0.name)) }
      }
    guard !query.isEmpty else { return rows }
    return rows.filter { $0.title.localizedCaseInsensitiveContains(query) }
  }

  /// Default, then the themes shipped in the app, then the ones the user installed.
  private var installedRows: [Row] {
    [Row(id: Row.defaultID, title: "Default", subtitle: listing.defaultSummary, pick: .default)]
      + listing.bundled.map { Self.row($0, subtitle: "Built in", pick: .qualified($0.id)) }
      + listing.installed.map { installed in
        Self.row(
          installed.summary, subtitle: installed.origin.map(Self.subtitle),
          pick: .qualified(installed.summary.id))
      }
  }

  func isActive(_ row: Row) -> Bool {
    row.pick == .default ? activeID == nil : row.id == activeID
  }

  func choose(_ row: Row) {
    do {
      error = nil
      // A failed save leaves the old check mark; the owner shows why.
      _ = try services.save(row.pick)
    } catch {
      self.error = error.localizedDescription
    }
  }

  private static func row(_ summary: ThemeSummary, subtitle: String? = nil, pick: ThemePick) -> Row {
    Row(
      id: summary.id, title: summary.name, subtitle: subtitle, swatch: summary.swatch ?? [],
      appearance: summary.appearance, pick: pick)
  }

  private static func subtitle(_ origin: InstalledThemeOrigin) -> String {
    [origin.extensionID, origin.license].compactMap { $0 }.joined(separator: " · ")
  }
}
