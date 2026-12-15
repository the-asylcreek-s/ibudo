import Foundation
import IbudoCore

/// What a workspace mode (local disk, forwarded owner) supplies for one search root: where the
/// paths come from and what reports changes. `FileSearchRootIndex` decides when to use it.
@MainActor
public protocol FileSearchIndexHost: AnyObject {
  /// Where the index stands; `.idle` when none was built.
  var indexStatus: FileSearchIndexStatus { get }
  /// Whether something is reporting changes under the root right now.
  var reportsChanges: Bool { get }
  /// The rebuild running now, if any.
  var inFlightRebuild: Task<Void, Never>? { get }
  /// Keeps the root watched. Called on every request, so it must be idempotent.
  func watchRoot()
  /// Records that the root changed while nobody wants its index. The next request rebuilds.
  func markIndexStale()
  /// Builds an index that is missing or failed. Nil when nothing could start. A rebuild reports its
  /// end to `FileSearchRootIndex.rebuildDidFinish`.
  func startRebuild() -> Task<Void, Never>?
  /// Marks the index stale and rebuilds it, serving the current snapshot until the new one lands.
  func rebuildStale() -> Task<Void, Never>?
}

/// The one rule set for a root's search index, whatever fills it: a request asks for the index and
/// a watch; a change marks it stale and rebuilds at a pace the rebuild cost allows; a new palette
/// session rescans an index that failed or that nothing has kept current.
@MainActor
public final class FileSearchRootIndex {
  public private(set) var isWanted = false
  private weak var host: (any FileSearchIndexHost)?
  private let minimumCooldown: @MainActor () -> Duration
  private var lastPaletteSessionID: Int?
  private var nextRebuildAt: ContinuousClock.Instant?
  private var pendingChange: Task<Void, Never>?

  public init(
    host: any FileSearchIndexHost,
    minimumCooldown: @escaping @MainActor () -> Duration = { .seconds(1) }
  ) {
    self.host = host
    self.minimumCooldown = minimumCooldown
  }

  /// Asks for the index. Returns the rebuild the caller can wait on, if one is running or started.
  /// `paletteSessionID` is set by a palette search; `retryingFailed` by callers with no session to
  /// retire a failed index, such as local control.
  @discardableResult
  public func request(
    paletteSessionID: Int? = nil, retryingFailed: Bool = false
  ) -> Task<Void, Never>? {
    guard let host else { return nil }
    let isFirstRequest = !isWanted
    isWanted = true
    host.watchRoot()
    let status = host.indexStatus
    // The first request builds unless the host finds an index already current or building.
    var rebuild = isFirstRequest
    var staleFirst = false
    if retryingFailed, status.isFailure { rebuild = true }
    if let paletteSessionID, paletteSessionID != lastPaletteSessionID {
      if status.isFailure {
        rebuild = true
      } else if !host.reportsChanges, status.isSearchable || lastPaletteSessionID != nil {
        // Nothing reports changes under the root, so the index may be stale.
        rebuild = true
        staleFirst = true
      }
      lastPaletteSessionID = paletteSessionID
    }
    if let running = host.inFlightRebuild { return running }
    guard rebuild else { return nil }
    return staleFirst ? host.rebuildStale() : host.startRebuild()
  }

  /// Something under the root changed.
  public func noteChange() {
    guard let host else { return }
    guard isWanted else {
      host.markIndexStale()
      return
    }
    guard pendingChange == nil else { return }
    let running = host.inFlightRebuild
    if running != nil || (nextRebuildAt ?? .now) > .now {
      // A busy root pauses between rebuilds; a quiet one refreshes at once.
      pendingChange = Task { [weak self] in
        await running?.value
        if let deadline = self?.nextRebuildAt {
          try? await ContinuousClock().sleep(until: deadline)
        }
        guard !Task.isCancelled, let self else { return }
        pendingChange = nil
        noteChange()
      }
      return
    }
    _ = host.rebuildStale()
  }

  /// Hosts call this as a rebuild ends, before it completes, so the next change waits in proportion.
  public func rebuildDidFinish(startedAt: ContinuousClock.Instant) {
    let completedAt = ContinuousClock.now
    nextRebuildAt = completedAt + max(minimumCooldown(), (completedAt - startedAt) * 10)
  }

  /// Marks the index as asked for without starting anything, for an explicit rebuild.
  public func want() {
    isWanted = true
  }

  /// Drops a rebuild that was waiting for its turn; an explicit rebuild replaces it.
  public func cancelPendingChange() {
    pendingChange?.cancel()
    pendingChange = nil
  }

  /// Drops waiting work and the pacing, for a closed or switched-away root.
  public func cancelPending() {
    cancelPendingChange()
    nextRebuildAt = nil
  }
}

extension FileSearchIndexStatus {
  fileprivate var isFailure: Bool {
    switch self {
    case .failed, .unavailable: true
    default: false
    }
  }

  fileprivate var isSearchable: Bool {
    switch self {
    case .ready, .limited, .stale: true
    default: false
    }
  }
}
