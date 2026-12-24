import Foundation
import IbudoCore

/// The search index of one remote folder, read from the SSH helper through the owning server into
/// a `FileSearchMirror`. `FileSearchRootIndex` decides when to rebuild.
///
/// A folder the helper watches (`watching` in its open reply) is followed: while palette requests keep
/// coming, a `FileSearchIndexFeed` long-polls the helper for deltas, so a file created, removed or
/// renamed there shows in results within about a second. The feed stops after `followIdle` without a
/// request (the helper then stops caring about the folder too, once its own idle time passes) or when the
/// helper cannot continue it, and the next request catches up with a refresh from the held cursor.
///
/// A folder the helper cannot watch is not followed: each new palette session refreshes the index once
/// (a delta from the held cursor) and typing sends no request.
@MainActor
public final class SSHFileSearchIndexHost: FileSearchIndexHost {
  /// Sends one index request under the caller's current authorization.
  public typealias Transport = @MainActor @Sendable (SSHFileIndexRequest) async throws -> SSHFileIndexResponse
  public static var feedRetryDelayForTesting: Duration?

  public let root: String
  private let noise: [String]
  public let mirror = FileSearchMirror()
  /// Bumps when the mirror's records change. A change after the first snapshot (a followed delta, a
  /// catch-up refresh) is announced to `onChange`: an open palette ranks again without a keystroke.
  public private(set) var revision = 0 {
    didSet { if oldValue != 0, revision != oldValue { onChange?() } }
  }
  public var onChange: (@MainActor () -> Void)?
  /// The feed ended, so nothing reports changes until the next request.
  public var onFollowingEnded: (@MainActor () -> Void)?
  public private(set) var status: FileSearchIndexStatus = .idle

  private var transport: Transport?
  /// Counts the requests, each of which brings its own authorization.
  private var transportRevision = 0
  /// Where the held index stands with the helper: its generation and the cursor the mirror has read to.
  private var feed: FileSearchIndexFeedToken?
  private var task: Task<Void, Never>?
  private var rootIndex: FileSearchRootIndex?
  /// The helper watches this folder, so `changes` can follow it. Set by the last open.
  private var isWatched = false
  private var following: FileSearchIndexFeed?
  /// The cursor of the delta the feed is applying: it becomes the held cursor once the mirror has it.
  private var pendingCursor: UInt64?
  /// The feed ended (idle, or the helper could not continue it): the next request catches up.
  private var needsCatchUp = false
  private var lastDemand = ContinuousClock.now
  private let followIdle: Duration
  /// Callers with no palette session count down from here, so each of their requests is a new one.
  private var nextSessionlessID = -1

  /// Nil unless `root` is a clean absolute path, which record paths are built under.
  public init?(root: String, noise: [String], followIdle: Duration = .seconds(60)) {
    guard SSHRemoteFilesRequest.isValidPath(root) else { return nil }
    self.root = root
    self.noise = noise
    self.followIdle = followIdle
  }

  deinit { task?.cancel() }  // the feed cancels itself when it goes with this host

  /// Asks for the index and returns the rebuild running or started, if any. A request carrying a
  /// palette session id refreshes at most once per session; one without refreshes every time.
  /// `transport` replaces the last one: each caller authorizes its own reads.
  @discardableResult
  public func requestIndex(paletteSessionID: Int?, transport: @escaping Transport) -> Task<Void, Never>? {
    self.transport = transport
    transportRevision += 1
    lastDemand = .now
    let index = rootIndex ?? FileSearchRootIndex(host: self)
    rootIndex = index
    var session = paletteSessionID
    if session == nil {
      session = nextSessionlessID
      nextSessionlessID -= 1
    }
    let rebuild = index.request(paletteSessionID: session)
    // The feed ended while nobody asked: catch up from the held cursor, then follow again.
    if rebuild == nil, needsCatchUp { return start(refreshing: feed != nil) }
    return rebuild
  }

  // MARK: FileSearchIndexHost

  public var indexStatus: FileSearchIndexStatus { status }
  public var reportsChanges: Bool { following?.isLive ?? false }
  public var inFlightRebuild: Task<Void, Never>? { task }

  /// The index exists only after a request, so it is always wanted and never marks stale.
  public func markIndexStale() {}

  public func startRebuild() -> Task<Void, Never>? { start(refreshing: false) }

  public func rebuildStale() -> Task<Void, Never>? { start(refreshing: feed != nil) }

  // MARK: Loading

  private func start(refreshing: Bool) -> Task<Void, Never>? {
    guard task == nil, let transport else { return task }
    if revision == 0 { status = .queued }
    let task = Task { [weak self] in
      guard let self else { return }
      await load(transport, refreshing: refreshing)
      self.task = nil
    }
    self.task = task
    return task
  }

  private func load(_ transport: Transport, refreshing: Bool) async {
    stopFollowing()
    do {
      if refreshing, await refresh(transport) { return }
      try await open(transport)
    } catch {
      if !Task.isCancelled { status = Self.status(of: error) }
    }
  }

  private static func status(of error: any Error) -> FileSearchIndexStatus {
    switch error as? SSHRemoteFilesError {
    case .unavailable, .staleContext: .unavailable(.remoteUnavailable)
    case .readFailure(.notFound): .unavailable(.missing)
    case .readFailure(.permissionDenied): .unavailable(.unreadable)
    case .readFailure(.notDirectory): .unavailable(.notDirectory)
    default: .failed(.failedIndexing, nil)
    }
  }

  /// Applies the delta since the held cursor. False when the index cannot be continued, or the
  /// call failed: the caller opens it again.
  private func refresh(_ transport: Transport) async -> Bool {
    guard let held = feed else { return false }
    do {
      guard
        case .refreshed(let changes) = try await transport(
          .refresh(root: root, indexGeneration: held.generation, cursor: held.cursor)),
        !changes.reset, changes.generation == held.generation
      else { return false }
      let delta = FileSearchDelta(
        upserts: try await records(changes.upserts), removedRelativePaths: changes.removes)
      let update = await mirror.apply(delta: delta)
      guard !Task.isCancelled else { return true }
      feed = FileSearchIndexFeedToken(generation: held.generation, cursor: changes.cursor)
      revision = update.revision
      status = status.updated(recordCount: update.recordCount, limited: Set(changes.limited))
      follow(limited: Set(changes.limited))
      return true
    } catch {
      return false
    }
  }

  private func open(_ transport: Transport) async throws {
    guard case .opened(let opened) = try await transport(.open(root: root, noise: noise)),
      (0...196).contains(opened.pages)
    else { throw SSHRemoteFilesError.protocolFailure }
    var records: [FileSearchRecord] = []
    for page in 0..<opened.pages {
      guard
        case .page(let values) = try await transport(
          .page(root: root, token: opened.token, page: page))
      else { throw SSHRemoteFilesError.protocolFailure }
      try Task.checkCancellation()
      records += try await self.records(values)
    }
    let reasons = Set(opened.limited)
    let summary = FileSearchIndexSummary(
      indexedCount: records.count, skippedCount: opened.skipped, limitedCount: reasons.count,
      maxDepthVisited: opened.depth, elapsedMilliseconds: opened.elapsed, limitReasons: reasons)
    let revision = await mirror.replace(records: records)
    try Task.checkCancellation()
    self.revision = revision
    feed = FileSearchIndexFeedToken(generation: opened.generation, cursor: opened.cursor)
    status = reasons.isEmpty ? .ready(summary) : .limited(summary)
    isWatched = opened.watching
    follow(limited: reasons)
  }

  // MARK: Following

  /// Starts following the helper's changes from the held cursor, if the helper watches the folder.
  private func follow(limited: Set<FileSearchLimitReason>) {
    needsCatchUp = false
    guard isWatched, let token = feed else { return }
    following = FileSearchIndexFeed(
      token: token, limited: limited, retryDelay: Self.feedRetryDelayForTesting ?? .seconds(2),
      fetch: { [weak self] token in
        guard let self else { return .reset }
        return try await poll(token)
      },
      apply: { [weak self] delta, limited in await self?.applyFollowed(delta, limited: limited) },
      reset: { [weak self] in self?.endFollowing() })
  }

  private func stopFollowing() {
    following?.cancel()
    following = nil
  }

  /// The feed ended without the index being lost: the next request refreshes from the held cursor.
  private func endFollowing() {
    following = nil
    needsCatchUp = true
    onFollowingEnded?()
  }

  /// One long poll. An answer of reset, or an authorization or helper that cannot serve it any more, ends
  /// the feed; a failed or timed out call is retried by the feed after a pause, as is one refused
  /// after a newer request brought an authorization of its own.
  private func poll(_ token: FileSearchIndexFeedToken) async throws -> FileSearchIndexChange {
    guard let transport, lastDemand.duration(to: .now) < followIdle else { return .reset }
    let sent = transportRevision
    do {
      guard
        case .refreshed(let changes) = try await transport(
          .changes(root: root, indexGeneration: token.generation, cursor: token.cursor))
      else { throw SSHRemoteFilesError.protocolFailure }
      guard !changes.reset, changes.generation == token.generation else { return .reset }
      let delta = FileSearchDelta(
        upserts: try await records(changes.upserts), removedRelativePaths: changes.removes)
      // A feed that was cancelled while it waited must not leave its cursor for the next feed to apply.
      try Task.checkCancellation()
      pendingCursor = changes.cursor
      return .delta(delta, limited: Set(changes.limited), cursor: changes.cursor)
    } catch let error as SSHRemoteFilesError where error == .staleContext || error == .unavailable {
      if transportRevision != sent { throw error }
      return .reset
    }
  }

  private func applyFollowed(_ delta: FileSearchDelta, limited: Set<FileSearchLimitReason>) async {
    let update = await mirror.apply(delta: delta)
    guard !Task.isCancelled else { return }
    if let cursor = pendingCursor, let held = feed {
      feed = FileSearchIndexFeedToken(generation: held.generation, cursor: cursor)
    }
    revision = update.revision
    status = status.updated(recordCount: update.recordCount, limited: limited)
  }

  /// Converting a page costs hidden and noise checks per record: up to 50k on a first open, so it
  /// runs off the main actor, which only does the bookkeeping.
  private func records(_ wire: [SSHFileIndexRecord]) async throws -> [FileSearchRecord] {
    let root = root
    return try await Task.detached(priority: .userInitiated) {
      try wire.map {
        try ServerFilesService.indexRecord(
          relativePath: $0.p, kind: $0.k, size: $0.s, modified: $0.m, root: root, generation: .initial)
      }
    }.value
  }
}

/// The hosts of the remote folders a palette searched lately, so a second palette session finds the
/// first one's index and refreshes it. A connection, helper session or folder that changes is a new
/// key: the host for the old one is never reused, and the least recently used is dropped past the cap.
@MainActor
public final class SSHFileSearchIndexStore {
  public struct Key: Hashable, Sendable {
    public let connectionID: String
    public let generation: String
    public let sessionID: String
    public let root: String
    public let noise: [String]

    public init(
      connectionID: String, generation: String, sessionID: String, root: String, noise: [String]
    ) {
      self.connectionID = connectionID
      self.generation = generation
      self.sessionID = sessionID
      self.root = root
      self.noise = noise
    }
  }

  private static let capacity = 4
  private var hosts: [(key: Key, host: SSHFileSearchIndexHost)] = []

  /// Called when any held host's index changes after its first snapshot.
  public var onIndexChanged: (@MainActor () -> Void)?
  /// Called when a held host stops following its folder.
  public var onFollowingEnded: (@MainActor (SSHFileSearchIndexHost) -> Void)?

  public init() {}

  public func host(for key: Key) -> SSHFileSearchIndexHost? {
    if let index = hosts.firstIndex(where: { $0.key == key }) {
      let entry = hosts.remove(at: index)
      hosts.append(entry)
      return entry.host
    }
    guard let host = SSHFileSearchIndexHost(root: key.root, noise: key.noise) else { return nil }
    host.onChange = { [weak self] in self?.onIndexChanged?() }
    host.onFollowingEnded = { [weak self, weak host] in
      if let host { self?.onFollowingEnded?(host) }
    }
    hosts.append((key, host))
    if hosts.count > Self.capacity { hosts.removeFirst() }
    return host
  }

  public func removeAll() { hosts.removeAll() }
}
