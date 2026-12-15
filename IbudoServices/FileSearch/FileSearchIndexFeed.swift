import Foundation
import IbudoCore

/// Where a server index stands for one client: the index's generation and how far the client has
/// read. A snapshot from `files.index.open` starts it; `files.index.changes` continues it.
public struct FileSearchIndexFeedToken: Sendable, Equatable {
  public let generation: String
  public let cursor: UInt64

  public init(generation: String, cursor: UInt64) {
    self.generation = generation
    self.cursor = cursor
  }
}

public enum FileSearchIndexChange: Sendable, Equatable {
  /// What changed after the token's cursor. `limited` is the server's current coverage limits.
  case delta(FileSearchDelta, limited: Set<FileSearchLimitReason>, cursor: UInt64)
  /// The server cannot continue from the token: it restarted, evicted the index, or the change was
  /// too big. Open the index again.
  case reset
}

/// Keeps one mirror current from the server's change reports: it asks for changes in a loop, hands
/// each delta to `apply`, and stops when the server says to start over (`reset`) or when cancelled.
/// A failed call is retried with the same token after a pause that doubles up to `maxRetryDelay` and
/// starts over after a success, so a server that comes back resumes or answers `reset`.
@MainActor
public final class FileSearchIndexFeed {
  public typealias Fetch = @Sendable (FileSearchIndexFeedToken) async throws -> FileSearchIndexChange

  /// Whether the server is reporting changes right now. False after a failed call, a reset or cancel.
  public private(set) var isLive = true
  private var task: Task<Void, Never>?

  /// `limited` are the coverage limits the snapshot reported; `apply` hears of a change to them too.
  public init(
    token: FileSearchIndexFeedToken,
    limited: Set<FileSearchLimitReason> = [],
    retryDelay: Duration = .seconds(2),
    maxRetryDelay: Duration = .seconds(30),
    fetch: @escaping Fetch,
    apply: @escaping @MainActor (FileSearchDelta, Set<FileSearchLimitReason>) async -> Void,
    reset: @escaping @MainActor () -> Void
  ) {
    task = Task { [weak self] in
      var token = token
      var limited = limited
      var delay = retryDelay
      while !Task.isCancelled, self != nil {
        do {
          let change = try await fetch(token)
          guard !Task.isCancelled, let self else { return }
          delay = retryDelay
          switch change {
          case .reset:
            isLive = false
            task = nil
            reset()
            return
          case .delta(let delta, let newLimited, let cursor):
            isLive = true
            token = FileSearchIndexFeedToken(generation: token.generation, cursor: cursor)
            if !delta.isEmpty || newLimited != limited {
              limited = newLimited
              await apply(delta, newLimited)
            }
          }
        } catch {
          guard !Task.isCancelled, let self else { return }
          isLive = false
          try? await Task.sleep(for: delay)
          delay = min(delay * 2, maxRetryDelay)
        }
      }
    }
  }

  deinit { task?.cancel() }

  public func cancel() {
    task?.cancel()
    task = nil
    isLive = false
  }
}

extension FileSearchIndexStatus {
  /// The same index after deltas: its count and limits as they stand now. A stale or failed
  /// status is a rebuild's to settle, so it stays as it is.
  public func updated(recordCount: Int, limited: Set<FileSearchLimitReason>) -> FileSearchIndexStatus {
    switch self {
    case .ready(var summary), .limited(var summary):
      summary.indexedCount = recordCount
      summary.limitReasons = limited
      summary.limitedCount = limited.count
      return limited.isEmpty ? .ready(summary) : .limited(summary)
    default:
      return self
    }
  }
}
