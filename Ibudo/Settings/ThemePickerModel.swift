import IbudoCore
import IbudoStorage
import Observation

/// What the picker needs from the app, so tests can stand in for the coordinator and the config.
struct ThemePickerServices {
  var list: () async -> ThemeListing
  /// The applied theme.
  var current: () -> ThemeResolution?
  /// The config's saved pick. It can differ from the applied theme until a reload resolves, or when
  /// the pick failed to resolve.
  var pickedID: () -> String?
  /// Saves the pick; the reload applies it. False when the save did not go through.
  var save: (ThemePick) async throws -> Bool
  var search: (String) async throws -> OpenVSXSearchResults
  /// Fetches and stores the theme; returns its installed local id.
  var install: (OpenVSXVariant) async throws -> String
  /// Re-fetches an installed theme from its extension's latest version; returns its local id.
  var update: (InstalledTheme) async throws -> String
  /// Applies a theme again by its qualified id, so changed colours show without a config change.
  var reapply: (String) async -> Void
  /// Deletes an installed theme's file by its local id.
  var delete: (String) throws -> Void
}

@MainActor @Observable
final class ThemePickerModel {
  enum Tab: Hashable { case installed, ghostty, openVSX }

  enum SearchState: Equatable {
    case idle, searching
    case results(OpenVSXSearchResults)
    case failed(String)
  }

  struct Row: Identifiable, Equatable {
    let id: String
    let title: String
    var subtitle: String?
    var swatch: [ThemeColor] = []
    var appearance: ThemeDefinition.Appearance?
    let pick: ThemePick

    static let defaultID = "default"
  }

  /// Installed Open VSX themes that came from one extension.
  struct ExtensionGroup: Identifiable, Equatable {
    let id: String
    let rows: [Row]
  }

  var tab = Tab.installed { didSet { if tab != oldValue { restartSearch() } } }
  var query = "" { didSet { if query != oldValue { restartSearch() } } }
  /// Shows only dark or only light themes; nil shows both.
  var appearance: ThemeDefinition.Appearance?
  private(set) var listing = ThemeListing()
  private(set) var isLoaded = false
  private(set) var current: ThemeResolution?
  private(set) var error: String?
  /// Counts finished `open()` calls, so the view can go to the current theme after each.
  private(set) var openCount = 0
  private(set) var searchState = SearchState.idle
  /// Open VSX variant ids being installed, and installed row ids being updated.
  private(set) var fetching: Set<String> = []
  /// One line per variant whose last install failed, cleared on its next tap.
  private(set) var variantErrors: [String: String] = [:]
  @ObservationIgnored private let services: ThemePickerServices
  @ObservationIgnored private let debounce: Duration
  @ObservationIgnored private var searchTask: Task<Void, Never>?
  /// Bumped on every restart, so a search that finishes late can tell it was replaced.
  @ObservationIgnored private var searchGeneration = 0
  /// The row clicked or stepped to last.
  @ObservationIgnored private var pickTarget: Row?
  @ObservationIgnored private var isPicking = false
  /// Bumped on every pick, so an install that finishes late can tell a newer one was made.
  @ObservationIgnored private var pickCount = 0

  init(services: ThemePickerServices, debounce: Duration = .milliseconds(350)) {
    self.services = services
    self.debounce = debounce
  }

  /// The page was opened: starts unfiltered, on the scope that holds the current theme.
  func open() async {
    refreshActive()
    query = ""
    appearance = nil
    let isGhostty = activeID?.hasPrefix(ThemeSourceID.ghostty.qualify("")) == true
    tab = isGhostty ? .ghostty : .installed
    await load()
    openCount += 1
  }

  func load() async {
    listing = await services.list()
    isLoaded = true
    refreshActive()
  }

  func refreshActive() { current = services.current() }

  var activeID: String? { current?.pickedID }

  var rows: [Row] {
    let rows: [Row] =
      switch tab {
      case .installed: installedRows
      case .ghostty: listing.ghostty.map { Self.row($0, pick: .ghostty($0.name)) }
      case .openVSX: []
      }
    return rows.filter {
      matchesAppearance($0.appearance)
        && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
    }
  }

  /// How many rows a scope holds; nil until loaded, and for Open VSX.
  func count(of tab: Tab) -> Int? {
    guard isLoaded else { return nil }
    return switch tab {
    case .installed: installedRows.count
    case .ghostty: listing.ghostty.count
    case .openVSX: nil
    }
  }

  /// Open VSX before anything is typed: the themes already installed from it.
  var installedExtensions: [ExtensionGroup] {
    let extensionIDs = Dictionary(
      uniqueKeysWithValues: listing.installed.compactMap { theme in
        openVSXExtensionID(of: theme).map { (theme.summary.id, $0) }
      })
    let rows = installedRows.filter {
      extensionIDs[$0.id] != nil && matchesAppearance($0.appearance)
    }
    return Dictionary(grouping: rows) { extensionIDs[$0.id] ?? "" }
      .sorted { $0.key < $1.key }
      .map { ExtensionGroup(id: $0.key, rows: $0.value) }
  }

  /// Search results without the variants the appearance filter hides.
  func filtered(_ extensions: [OpenVSXExtension]) -> [OpenVSXExtension] {
    extensions.compactMap { item in
      var item = item
      item.variants.removeAll { !matchesAppearance($0.appearance) }
      return item.variants.isEmpty ? nil : item
    }
  }

  /// The applied theme, shown above the scopes whatever they list.
  var currentRow: Row? {
    guard let current else { return nil }
    guard let id = current.pickedID else { return defaultRow }
    return Row(
      id: id, title: current.theme.name, subtitle: sourceName(of: id),
      swatch: ThemeSummary.swatch(of: current.theme), appearance: current.theme.appearance,
      pick: .qualified(id))
  }

  private func sourceName(of id: String) -> String {
    switch ThemeSourceID(rawValue: String(id.prefix { $0 != ":" })) {
    case .ghostty: "Ghostty"
    case .bundled: "Built in"
    default:
      listing.installed.first { $0.summary.id == id }.flatMap(openVSXExtensionID) ?? "Installed"
    }
  }

  private var defaultRow: Row {
    // The applied theme follows macOS between light and dark; the listing's is from its last load.
    let theme = current.flatMap { $0.pickedID == nil ? $0 : nil } ?? listing.defaultTheme
    return Row(
      id: Row.defaultID, title: "Default",
      subtitle: theme.map(DefaultThemeResolver.summary(for:)),
      swatch: theme.map { ThemeSummary.swatch(of: $0.theme) } ?? [],
      appearance: theme?.theme.appearance, pick: .default)
  }

  /// Default, then the themes shipped in the app and the ones the user installed as one list by name.
  private var installedRows: [Row] {
    let themes =
      listing.bundled.map { Self.row($0, subtitle: "Built in", pick: .qualified($0.id)) }
      + listing.installed.map { installed in
        Self.row(
          installed.summary, subtitle: installed.origin.map(Self.subtitle),
          pick: .qualified(installed.summary.id))
      }
    return [defaultRow]
      + themes.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  private func matchesAppearance(_ other: ThemeDefinition.Appearance?) -> Bool {
    appearance == nil || appearance == other
  }

  func isActive(_ row: Row) -> Bool {
    row.pick == .default ? activeID == nil : row.id == activeID
  }

  func choose(_ row: Row) async {
    do {
      error = nil
      // A failed save leaves the old check mark; the owner shows why.
      _ = try await services.save(row.pick)
    } catch {
      self.error = error.localizedDescription
    }
  }

  /// Moves the pick up or down the listed themes and returns the row to keep in sight. Search results
  /// are left alone, because choosing one downloads it.
  @discardableResult
  func step(by offset: Int) -> Row? {
    let rows: [Row] =
      if tab != .openVSX {
        self.rows
      } else {
        searchState == .idle ? installedExtensions.flatMap(\.rows) : []
      }
    guard !rows.isEmpty else { return nil }
    let from = rows.firstIndex { isPicking ? $0.id == pickTarget?.id : isActive($0) }
    let index = from.map { min(max($0 + offset, 0), rows.count - 1) } ?? 0
    if index != from { pick(rows[index]) }
    return rows[index]
  }

  /// One save runs at a time. Picks made meanwhile only move the target, so the newest one wins and a
  /// held arrow key skips the themes in between.
  func pick(_ row: Row) {
    pickTarget = row
    pickCount += 1
    guard !isPicking else { return }
    isPicking = true
    Task {
      var applied: String?
      while let target = pickTarget, target.id != applied {
        await choose(target)
        refreshActive()
        applied = target.id
      }
      isPicking = false
    }
  }

  /// Only themes installed from Open VSX can be deleted; built-in, Ghostty and hand-written ones
  /// cannot.
  func canDelete(_ row: Row) -> Bool {
    listing.installed.contains { $0.summary.id == row.id && isFromOpenVSX($0) }
  }

  private func isFromOpenVSX(_ theme: InstalledTheme) -> Bool {
    theme.origin?.kind == ThemeSourceID.openVSX.rawValue
  }

  /// `namespace/name`, for a theme installed from Open VSX.
  private func openVSXExtensionID(of theme: InstalledTheme) -> String? {
    isFromOpenVSX(theme) ? theme.origin?.extensionID : nil
  }

  /// Deletes the theme's file and reloads the listing. A picked theme falls back to Default first,
  /// so the config never points at a missing file.
  func delete(_ row: Row) async {
    guard canDelete(row) else { return }
    error = nil
    do {
      if services.pickedID() == row.id {
        let saved = try await services.save(.default)
        if !saved {
          error = Self.applyFailure
          return
        }
      }
      try services.delete(String(row.id.dropFirst(ThemeSourceID.installed.qualify("").count)))
    } catch {
      self.error = error.localizedDescription
    }
    await load()
  }

  /// The installed copy of a variant, whatever version it was installed at.
  private func installedCopy(of variant: OpenVSXVariant) -> InstalledTheme? {
    let extensionID = "\(variant.namespace)/\(variant.extensionName)"
    return listing.installed.first {
      openVSXExtensionID(of: $0) == extensionID && $0.origin?.label == variant.label
    }
  }

  /// The colours of the variant's installed copy; nil while it is not installed.
  func swatch(of variant: OpenVSXVariant) -> [ThemeColor]? {
    installedCopy(of: variant)?.summary.swatch
  }

  /// A variant is active when its installed copy is the picked theme.
  func isActive(_ variant: OpenVSXVariant) -> Bool {
    guard let activeID, let installed = installedCopy(of: variant) else { return false }
    return installed.summary.id == activeID
  }

  private func restartSearch() {
    searchTask?.cancel()
    searchGeneration += 1
    searchTask = nil
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard tab == .openVSX, !text.isEmpty else {
      searchState = .idle
      return
    }
    searchState = .searching
    let generation = searchGeneration
    searchTask = Task { [weak self, debounce] in
      do {
        try await Task.sleep(for: debounce)
        guard let services = self?.services else { return }
        let results = try await services.search(text)
        self?.finishSearch(.results(results), generation: generation)
      } catch {
        let message = (error as? OpenVSXError)?.errorDescription ?? "Could not search Open VSX."
        self?.finishSearch(.failed(message), generation: generation)
      }
    }
  }

  /// A cancelled or replaced search sets nothing.
  private func finishSearch(_ state: SearchState, generation: Int) {
    guard generation == searchGeneration else { return }
    searchState = state
  }

  /// Picks the variant's installed copy, or installs the theme first, and reloads so it shows under
  /// Installed. One install or update runs at a time, and a theme picked meanwhile keeps its place,
  /// so the theme saved last is the one clicked last.
  func choose(_ variant: OpenVSXVariant) async {
    if let installed = installedCopy(of: variant) {
      variantErrors[variant.id] = nil
      pickCount += 1
      await save(.qualified(installed.summary.id), errorKey: variant.id)
      return
    }
    guard fetching.isEmpty else { return }
    variantErrors[variant.id] = nil
    fetching.insert(variant.id)
    defer { fetching.remove(variant.id) }
    let picksBefore = pickCount
    let id: String
    do {
      id = try await services.install(variant)
    } catch {
      variantErrors[variant.id] = (error as? OpenVSXError)?.errorDescription ?? Self.applyFailure
      return
    }
    if pickCount == picksBefore {
      await save(.qualified(ThemeSourceID.installed.qualify(id)), errorKey: variant.id)
    }
    // The file is installed even when the save failed, so it is listed either way.
    await load()
  }

  private func save(_ pick: ThemePick, errorKey: String) async {
    do {
      let saved = try await services.save(pick)
      if !saved { variantErrors[errorKey] = Self.applyFailure }
    } catch {
      variantErrors[errorKey] = error.localizedDescription
    }
  }

  /// Re-fetches an installed Open VSX theme from the latest version of its extension, then
  /// re-applies it if it is the picked theme. The config does not change.
  func update(_ row: Row) async {
    guard canDelete(row), fetching.isEmpty,
      let theme = listing.installed.first(where: { $0.summary.id == row.id })
    else { return }
    fetching.insert(row.id)
    defer { fetching.remove(row.id) }
    error = nil
    do {
      let id = ThemeSourceID.installed.qualify(try await services.update(theme))
      if services.pickedID() == id { await services.reapply(id) }
    } catch {
      self.error = error.localizedDescription
    }
    await load()
  }

  func isUpdating(_ row: Row) -> Bool { fetching.contains(row.id) }

  private static let applyFailure = "Could not apply this theme."

  private static func row(_ summary: ThemeSummary, subtitle: String? = nil, pick: ThemePick) -> Row {
    Row(
      id: summary.id, title: summary.name, subtitle: subtitle, swatch: summary.swatch ?? [],
      appearance: summary.appearance, pick: pick)
  }

  private static func subtitle(_ origin: InstalledThemeOrigin) -> String {
    [origin.extensionID, origin.license].compactMap { $0 }.joined(separator: " · ")
  }
}
