import Foundation

public struct ThemeCatalog: Sendable {
  /// A bare name (a pre-source config value such as `gruvbox`) is looked up in these sources, in this order.
  static let legacyNameOrder: [ThemeSourceID] = [.installed, .ghostty, .bundled]

  public let sources: [any ThemeSource]

  public init(sources: [any ThemeSource]) {
    self.sources = sources
  }

  /// Summaries of every source in catalog order. A failing source is reported, not fatal.
  public func list() async -> (
    summaries: [ThemeSummary], failures: [ThemeSourceID: ThemeError]
  ) {
    var summaries: [ThemeSummary] = []
    var failures: [ThemeSourceID: ThemeError] = [:]
    for source in sources {
      do {
        summaries += try await source.list()
      } catch {
        failures[source.id] = error as? ThemeError ?? .unreadable
      }
    }
    return (summaries, failures)
  }

  /// `"source:id"`, or a bare legacy name searched installed → ghostty → bundled.
  public func load(qualified: String) async throws -> ThemeDefinition {
    if let colon = qualified.firstIndex(of: ":"),
      let sourceID = ThemeSourceID(rawValue: String(qualified[..<colon]))
    {
      guard let source = sources.first(where: { $0.id == sourceID }) else {
        throw ThemeError.notFound
      }
      return try await source.load(id: String(qualified[qualified.index(after: colon)...]))
    }
    for sourceID in Self.legacyNameOrder {
      guard let source = sources.first(where: { $0.id == sourceID }) else { continue }
      do {
        return try await source.load(id: qualified)
      } catch ThemeError.notFound {
        continue
      }
    }
    throw ThemeError.notFound
  }
}
