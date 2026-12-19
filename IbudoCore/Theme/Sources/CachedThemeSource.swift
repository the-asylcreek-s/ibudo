import Foundation

/// Lists `source` once and reuses the result, for sources whose files do not change while the app runs.
/// `load` is not cached. A failed listing is retried by the next call.
public final class CachedThemeSource: ThemeSource, @unchecked Sendable {
  public var id: ThemeSourceID { source.id }
  private let source: any ThemeSource
  private let lock = NSLock()
  private var listing: Task<[ThemeSummary], Error>?

  public init(_ source: any ThemeSource) {
    self.source = source
  }

  public func list() async throws -> [ThemeSummary] {
    let task = lock.withLock {
      if let listing { return listing }
      let task = Task { try await source.list() }
      listing = task
      return task
    }
    do {
      return try await task.value
    } catch {
      // A newer retry may already have replaced the failed listing.
      lock.withLock { if listing == task { listing = nil } }
      throw error
    }
  }

  public func load(id: String) async throws -> ThemeDefinition {
    try await source.load(id: id)
  }
}
