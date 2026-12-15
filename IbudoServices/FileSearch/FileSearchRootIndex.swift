import Foundation
import IbudoCore

/// What a workspace mode (local disk, forwarded owner) supplies for one search root: where the
/// index stands and how to build it. `FileSearchRootIndex` decides when to use it.
@MainActor
public protocol FileSearchIndexHost: AnyObject {
  /// Where the index stands; `.idle` when none was built.
  var indexStatus: FileSearchIndexStatus { get }
  /// Whether the server is reporting changes to the index right now.
  var reportsChanges: Bool { get }
  /// The rebuild running now, if any.
  var inFlightRebuild: Task<Void, Never>? { get }
  /// Records that the root changed while nobody wants its index. The next request rebuilds.
  func markIndexStale()
  /// Builds an index that is missing or failed. Nil when nothing could start.
  func startRebuild() -> Task<Void, Never>?
  /// Marks the index stale and rebuilds it, serving the current snapshot until the new one lands.
  func rebuildStale() -> Task<Void, Never>?
}

/// The one rule set for a root's search index, whatever fills it: a request asks for the index; a
/// root nobody asked for goes stale when it changes; a new palette session rescans an index that
/// failed or that nothing is keeping current. Once built, the server reports changes as deltas, so
/// a change never starts a rebuild.
@MainActor
public final class FileSearchRootIndex {
  public private(set) var isWanted = false
  private weak var host: (any FileSearchIndexHost)?
  private var lastPaletteSessionID: Int?

  public init(host: any FileSearchIndexHost) {
    self.host = host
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

  /// Something under the root changed. A wanted root hears of it from the server's delta feed; one
  /// nobody asked for has no feed, so its loaded snapshot must stop counting as current.
  public func noteChange() {
    guard !isWanted else { return }
    host?.markIndexStale()
  }

  /// Marks the index as asked for without starting anything, for an explicit rebuild.
  public func want() {
    isWanted = true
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
