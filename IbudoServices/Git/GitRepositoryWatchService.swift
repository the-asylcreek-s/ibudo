import CoreServices
import Foundation
import IbudoCore

public struct GitRepositoryRawWatchFlags: OptionSet, Sendable, Equatable, Hashable {
  public let rawValue: UInt32

  public init(rawValue: UInt32) {
    self.rawValue = rawValue
  }

  public static let mustScanSubdirectories = Self(rawValue: 1 << 0)
  public static let userDropped = Self(rawValue: 1 << 1)
  public static let kernelDropped = Self(rawValue: 1 << 2)
  public static let rootChanged = Self(rawValue: 1 << 3)
  public static let itemCreated = Self(rawValue: 1 << 4)
  public static let itemRemoved = Self(rawValue: 1 << 5)
  public static let itemRenamed = Self(rawValue: 1 << 6)
  public static let itemModified = Self(rawValue: 1 << 7)
  public static let itemMetadataModified = Self(rawValue: 1 << 8)
  public static let itemOwnerChanged = Self(rawValue: 1 << 9)
  public static let itemXattrModified = Self(rawValue: 1 << 10)
  public static let itemFinderInfoModified = Self(rawValue: 1 << 11)
  public static let itemCloned = Self(rawValue: 1 << 12)
  public static let itemIsFile = Self(rawValue: 1 << 13)
  public static let itemIsDirectory = Self(rawValue: 1 << 14)
  public static let itemIsSymlink = Self(rawValue: 1 << 15)
  public static let unknown = Self(rawValue: 1 << 31)
}

public struct GitRepositoryRawWatchEntry: Sendable, Equatable {
  public let path: String
  public var flags: GitRepositoryRawWatchFlags

  public init(path: String, flags: GitRepositoryRawWatchFlags) {
    self.path = path
    self.flags = flags
  }
}

public enum GitRepositoryRawWatchItem: Sendable, Equatable {
  case event(path: String, flags: GitRepositoryRawWatchFlags)
  /// Everything one FSEvents callback reported, one entry per path.
  case batch([GitRepositoryRawWatchEntry])
  case failure(String)
}

public enum GitRepositoryWatchStartOutcome: Sendable, Equatable {
  case started(at: Date)
  case failed(diagnosticCode: String)
}

public struct GitRepositoryRawWatchSession: Sendable {
  public let items: AsyncStream<GitRepositoryRawWatchItem>
  public let startOutcome: GitRepositoryWatchStartOutcome

  public init(
    items: AsyncStream<GitRepositoryRawWatchItem>,
    startOutcome: GitRepositoryWatchStartOutcome
  ) {
    self.items = items
    self.startOutcome = startOutcome
  }
}

public protocol GitRepositoryWatchSourceStreaming: Sendable {
  func stream(
    for layout: GitRepositoryWatchLayout
  ) async -> GitRepositoryRawWatchSession
}

protocol GitRepositoryFSEventStreamLifecycle: Sendable {
  func start(_ stream: FSEventStreamRef) -> Bool
  func stop(_ stream: FSEventStreamRef)
  func invalidate(_ stream: FSEventStreamRef)
  func release(_ stream: FSEventStreamRef)
}

private struct SystemGitRepositoryFSEventStreamLifecycle:
  GitRepositoryFSEventStreamLifecycle
{
  func start(_ stream: FSEventStreamRef) -> Bool {
    FSEventStreamStart(stream)
  }

  func stop(_ stream: FSEventStreamRef) {
    FSEventStreamStop(stream)
  }

  func invalidate(_ stream: FSEventStreamRef) {
    FSEventStreamInvalidate(stream)
  }

  func release(_ stream: FSEventStreamRef) {
    FSEventStreamRelease(stream)
  }
}

public protocol GitRepositoryWatchLayoutValidating: Sendable {
  func validate(
    _ layout: GitRepositoryWatchLayout,
    requestID: GitRequestID
  ) async throws -> GitRepositoryWatchLayout
}

public final class GitResolvedRepositoryWatchLayoutValidator:
  GitRepositoryWatchLayoutValidating, @unchecked Sendable
{
  private let resolver: GitRepositoryWatchLayoutResolver

  public init(resolver: GitRepositoryWatchLayoutResolver = GitRepositoryWatchLayoutResolver()) {
    self.resolver = resolver
  }

  public func validate(
    _ layout: GitRepositoryWatchLayout,
    requestID: GitRequestID
  ) async throws -> GitRepositoryWatchLayout {
    let currentLayout = try await resolver.resolve(
      repositoryID: layout.repositoryID,
      requestID: requestID
    )
    guard currentLayout == layout else {
      throw GitRepositoryWatchLayoutResolverError.repositoryMismatch
    }
    return currentLayout
  }
}

public struct GitRepositoryWatchEvent: Sendable, Equatable {
  public let repositoryID: GitRepositoryID
  public let path: String
  public let roles: Set<GitRepositoryWatchSourceRole>
  public let flags: GitRepositoryRawWatchFlags
  public let signals: [GitRepositoryWatchSignal]

  public init(
    repositoryID: GitRepositoryID,
    path: String,
    roles: Set<GitRepositoryWatchSourceRole>,
    flags: GitRepositoryRawWatchFlags,
    signals: [GitRepositoryWatchSignal]
  ) {
    self.repositoryID = repositoryID
    self.path = path
    self.roles = roles
    self.flags = flags
    self.signals = signals
  }
}

public enum GitRepositoryWatchItem: Sendable, Equatable {
  case event(GitRepositoryWatchEvent)
  case signal(GitRepositoryWatchSignal)
}

public protocol GitRepositoryWatchSubscription: Sendable {
  var items: AsyncStream<GitRepositoryWatchItem> { get }
  var startOutcome: GitRepositoryWatchStartOutcome { get }
  func stop()
}

public struct GitRepositoryWatchService: Sendable {
  private let source: any GitRepositoryWatchSourceStreaming
  private let validator: any GitRepositoryWatchLayoutValidating

  public init(
    source: any GitRepositoryWatchSourceStreaming = FSEventsGitRepositoryWatchSource(),
    validator: any GitRepositoryWatchLayoutValidating =
      GitResolvedRepositoryWatchLayoutValidator()
  ) {
    self.source = source
    self.validator = validator
  }

  public func startWatching(
    _ layout: GitRepositoryWatchLayout
  ) async -> any GitRepositoryWatchSubscription {
    let validatedLayout: GitRepositoryWatchLayout
    do {
      validatedLayout = try await validator.validate(
        layout,
        requestID: GitRequestID("git-watch-\(UUID().uuidString)")
      )
    } catch {
      return Self.failedValidationSubscription()
    }

    let sourceSession = await source.stream(for: validatedLayout)
    let noise = GitRepositoryWatchNoise(layout: validatedLayout)
    let stopBox = GitRepositoryWatchStopBox()
    let stream = AsyncStream<GitRepositoryWatchItem> { continuation in
      let terminationBox = GitRepositoryWatchTerminationBox()
      let task = Task {
        for await item in sourceSession.items {
          switch item {
          case .event(let path, let flags):
            guard !noise.contains(path) else { continue }
            continuation.yield(.event(Self.event(
              path: path,
              flags: flags,
              layout: validatedLayout
            )))
          case .batch(let entries):
            for event in Self.events(from: entries, layout: validatedLayout, noise: noise) {
              continuation.yield(.event(event))
            }
          case .failure(let message):
            continuation.yield(.signal(.failure(message)))
            terminationBox.finish()
            return
          }
        }
        terminationBox.finish()
      }
      terminationBox.install {
        continuation.yield(.signal(.streamFinished))
        continuation.finish()
      }
      stopBox.install {
        task.cancel()
        terminationBox.finish()
      }
      continuation.onTermination = { _ in stopBox.stop() }
    }
    return DefaultGitRepositoryWatchSubscription(
      items: stream,
      startOutcome: sourceSession.startOutcome,
      stopBox: stopBox
    )
  }

  private static func failedValidationSubscription() -> any GitRepositoryWatchSubscription {
    let stream = AsyncStream<GitRepositoryWatchItem> { continuation in
      continuation.yield(.signal(.failure(
        "Git repository watch layout validation failed"
      )))
      continuation.yield(.signal(.streamFinished))
      continuation.finish()
    }
    return DefaultGitRepositoryWatchSubscription(
      items: stream,
      startOutcome: .failed(diagnosticCode: "git_watch_layout_validation_failed"),
      stopBox: GitRepositoryWatchStopBox()
    )
  }

  private static func event(
    path: String,
    flags: GitRepositoryRawWatchFlags,
    layout: GitRepositoryWatchLayout
  ) -> GitRepositoryWatchEvent {
    let roles = logicalRoles(path: path, layout: layout)
    return GitRepositoryWatchEvent(
      repositoryID: layout.repositoryID,
      path: path,
      roles: roles,
      flags: flags,
      signals: signals(flags: flags, roles: roles)
    )
  }

  /// A burst repeats the same signals, and consumers act per signal, so an entry whose signals were
  /// all already produced by an earlier entry of the batch adds nothing.
  static func events(
    from entries: [GitRepositoryRawWatchEntry],
    layout: GitRepositoryWatchLayout,
    noise: GitRepositoryWatchNoise
  ) -> [GitRepositoryWatchEvent] {
    var seen: Set<GitRepositoryWatchSignal> = []
    var events: [GitRepositoryWatchEvent] = []
    for entry in entries where !noise.contains(entry.path) {
      let event = event(path: entry.path, flags: entry.flags, layout: layout)
      guard !seen.isSuperset(of: event.signals) else { continue }
      seen.formUnion(event.signals)
      events.append(event)
    }
    return events
  }

  private static func logicalRoles(
    path: String,
    layout: GitRepositoryWatchLayout
  ) -> Set<GitRepositoryWatchSourceRole> {
    var roles: Set<GitRepositoryWatchSourceRole> = []
    for source in layout.watchSources {
      let isRecursive = source.roles.contains(.worktree) || source.roles.contains(.refs)
      if path == source.path || (isRecursive && path.hasPrefix(source.path + "/")) {
        roles.formUnion(source.roles)
      }
    }
    return roles
  }

  private static func signals(
    flags: GitRepositoryRawWatchFlags,
    roles: Set<GitRepositoryWatchSourceRole>
  ) -> [GitRepositoryWatchSignal] {
    var signals: [GitRepositoryWatchSignal] = []
    if roles.contains(.worktree) {
      if flags.contains(.itemCreated) {
        signals.append(.worktreeContent(.created))
      }
      if flags.contains(.itemModified) || flags.contains(.itemMetadataModified) {
        signals.append(.worktreeContent(.changed))
      }
      if flags.contains(.itemRemoved) {
        signals.append(.worktreeContent(.removed))
      }
      if flags.contains(.itemRenamed) {
        signals.append(.worktreeContent(.renamed))
      }
    }
    if roles.contains(.index) {
      signals.append(.indexReplacement)
    }
    if roles.contains(.head) {
      signals.append(.headReplacement)
    }
    if roles.contains(.refs) {
      signals.append(.refsChanged)
    }
    if roles.contains(.packedRefs) {
      signals.append(.packedRefsChanged)
    }
    if roles.contains(.stashRef) {
      signals.append(.stashRefChanged)
    }
    if flags.contains(.rootChanged) {
      signals.append(.rootChanged)
    }
    if flags.intersection([.mustScanSubdirectories, .userDropped, .kernelDropped]).isEmpty == false {
      signals.append(.droppedDetail)
    }
    if flags.contains(.unknown) {
      signals.append(.unknown)
    }
    if roles.isEmpty {
      signals.append(.unclassifiable)
    } else if signals.isEmpty {
      signals.append(.unknown)
    }
    return signals
  }
}

/// Git writes thousands of object and reflog files per commit or fetch. Nothing the repository
/// status depends on lives there (HEAD, the index and refs are siblings), but the worktree watch
/// covers them whenever the git directory sits inside the worktree.
struct GitRepositoryWatchNoise: Sendable {
  private let directories: [String]

  init(layout: GitRepositoryWatchLayout) {
    var directories: [String] = []
    for gitDirectory in [layout.worktreeGitDirectory, layout.commonGitDirectory] {
      for name in ["objects", "logs"] {
        let directory = gitDirectory + "/" + name
        if !directories.contains(directory) {
          directories.append(directory)
        }
      }
    }
    self.directories = directories
  }

  func contains(_ path: String) -> Bool {
    directories.contains { path == $0 || path.hasPrefix($0 + "/") }
  }
}

public final class FSEventsGitRepositoryWatchSource:
  GitRepositoryWatchSourceStreaming, @unchecked Sendable
{
  private let lock = NSLock()
  private let lifecycle: any GitRepositoryFSEventStreamLifecycle
  private var watchers: [UUID: GitRepositoryFSEventsWatcher] = [:]

  public convenience init() {
    self.init(lifecycle: SystemGitRepositoryFSEventStreamLifecycle())
  }

  init(lifecycle: any GitRepositoryFSEventStreamLifecycle) {
    self.lifecycle = lifecycle
  }

  static func physicalWatchDirectories(
    for layout: GitRepositoryWatchLayout
  ) throws -> [String] {
    try GitRepositoryFSEventsWatcher.physicalPaths(for: layout)
  }

  public func stream(
    for layout: GitRepositoryWatchLayout
  ) async -> GitRepositoryRawWatchSession {
    let stream = AsyncStream<GitRepositoryRawWatchItem>.makeStream()
    do {
      let id = UUID()
      let watcher = try GitRepositoryFSEventsWatcher(
        layout: layout,
        continuation: stream.continuation,
        lifecycle: lifecycle
      )
      retain(watcher, id: id)
      stream.continuation.onTermination = { _ in
        watcher.stop()
        self.release(id: id)
      }
      return GitRepositoryRawWatchSession(
        items: stream.stream,
        startOutcome: watcher.start()
      )
    } catch {
      stream.continuation.yield(.failure("\(error)"))
      stream.continuation.finish()
      return GitRepositoryRawWatchSession(
        items: stream.stream,
        startOutcome: .failed(diagnosticCode: "git_watch_fsevents_create_failed")
      )
    }
  }

  private func retain(_ watcher: GitRepositoryFSEventsWatcher, id: UUID) {
    lock.lock()
    watchers[id] = watcher
    lock.unlock()
  }

  private func release(id: UUID) {
    lock.lock()
    watchers.removeValue(forKey: id)
    lock.unlock()
  }

  func waitForNoActiveWatchers(timeout: Duration) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
      if hasNoActiveWatchers() {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return hasNoActiveWatchers()
  }

  private func hasNoActiveWatchers() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let isEmpty = watchers.isEmpty
    return isEmpty
  }
}

final class GitRepositoryFSEventsWatcher: @unchecked Sendable {
  private let continuation: AsyncStream<GitRepositoryRawWatchItem>.Continuation
  private let lifecycle: any GitRepositoryFSEventStreamLifecycle
  private let paths: [String]
  private let queue = DispatchQueue(label: "com.ibudo.git-watch.fsevents")
  private let lock = NSLock()
  private var stream: FSEventStreamRef?
  private var streamStarted = false
  private var stopped = false

  init(
    layout: GitRepositoryWatchLayout,
    continuation: AsyncStream<GitRepositoryRawWatchItem>.Continuation,
    lifecycle: any GitRepositoryFSEventStreamLifecycle
  ) throws {
    self.continuation = continuation
    self.lifecycle = lifecycle
    paths = try Self.physicalPaths(for: layout)
  }

  func start() -> GitRepositoryWatchStartOutcome {
    var context = FSEventStreamContext(
      version: 0,
      info: Unmanaged.passUnretained(self).toOpaque(),
      // The stream owns a retain on the watcher so callbacks already queued
      // when `stop()` runs never reach a freed watcher.
      retain: { info in
        guard let info else { return nil }
        _ = Unmanaged<GitRepositoryFSEventsWatcher>.fromOpaque(info).retain()
        return info
      },
      release: { info in
        guard let info else { return }
        Unmanaged<GitRepositoryFSEventsWatcher>.fromOpaque(info).release()
      },
      copyDescription: nil
    )
    let createFlags = FSEventStreamCreateFlags(
      kFSEventStreamCreateFlagFileEvents
        | kFSEventStreamCreateFlagUseCFTypes
        | kFSEventStreamCreateFlagWatchRoot
    )
    guard let nextStream = FSEventStreamCreate(
      nil,
      { _, info, count, paths, flags, _ in
        guard let info else { return }
        Unmanaged<GitRepositoryFSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
          .receive(count: count, paths: paths, flags: flags)
      },
      &context,
      paths as CFArray,
      FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
      0.1,
      createFlags
    ) else {
      continuation.yield(.failure("Unable to create Git FSEvents stream"))
      continuation.finish()
      return .failed(diagnosticCode: "git_watch_fsevents_create_failed")
    }
    FSEventStreamSetDispatchQueue(nextStream, queue)
    guard lifecycle.start(nextStream) else {
      lifecycle.invalidate(nextStream)
      lifecycle.release(nextStream)
      continuation.yield(.failure("Unable to start Git FSEvents stream"))
      continuation.finish()
      return .failed(diagnosticCode: "git_watch_fsevents_start_failed")
    }
    lock.lock()
    stream = nextStream
    streamStarted = true
    lock.unlock()
    return .started(at: Date())
  }

  func stop() {
    lock.lock()
    guard stopped == false else {
      lock.unlock()
      return
    }
    stopped = true
    let existing = stream
    let existingStarted = streamStarted
    stream = nil
    streamStarted = false
    lock.unlock()
    if let existing {
      if existingStarted {
        lifecycle.stop(existing)
      }
      lifecycle.invalidate(existing)
      lifecycle.release(existing)
    }
    continuation.finish()
  }

  private func receive(
    count: Int,
    paths: UnsafeMutableRawPointer,
    flags: UnsafePointer<FSEventStreamEventFlags>
  ) {
    let changedPaths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
    var entries: [GitRepositoryRawWatchEntry] = []
    var indexByPath: [String: Int] = [:]
    for index in 0..<count {
      guard let path = changedPaths[index] as? String else { continue }
      let eventFlags = Self.flags(from: flags[index])
      if let existing = indexByPath[path] {
        entries[existing].flags.formUnion(eventFlags)
      } else {
        indexByPath[path] = entries.count
        entries.append(GitRepositoryRawWatchEntry(path: path, flags: eventFlags))
      }
    }
    deliver(batch: entries)
  }

  func deliver(batch: [GitRepositoryRawWatchEntry]) {
    lock.lock()
    defer { lock.unlock() }
    guard stopped == false, batch.isEmpty == false else { return }
    continuation.yield(.batch(batch))
  }

  func deliver(path: String, flags: GitRepositoryRawWatchFlags) {
    lock.lock()
    defer { lock.unlock() }
    guard stopped == false else { return }
    continuation.yield(.event(path: path, flags: flags))
  }

  fileprivate static func physicalPaths(for layout: GitRepositoryWatchLayout) throws -> [String] {
    var paths: [String] = []
    for source in layout.watchSources {
      let path = try nearestExistingDirectory(source.path)
      if paths.contains(where: { contains(path: path, in: $0) }) {
        continue
      }
      paths.removeAll { contains(path: $0, in: path) }
      paths.append(path)
    }
    return paths
  }

  private static func contains(path: String, in root: String) -> Bool {
    root == "/" || path == root || path.hasPrefix(root + "/")
  }

  private static func nearestExistingDirectory(_ path: String) throws -> String {
    var candidate = path
    while true {
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
        isDirectory.boolValue
      {
        return candidate
      }
      guard candidate != "/" else { throw CocoaError(.fileNoSuchFile) }
      let parent = (candidate as NSString).deletingLastPathComponent
      candidate = parent.isEmpty ? "/" : parent
    }
  }

  private static func flags(
    from rawFlags: FSEventStreamEventFlags
  ) -> GitRepositoryRawWatchFlags {
    var flags: GitRepositoryRawWatchFlags = []
    let mappings: [(FSEventStreamEventFlags, GitRepositoryRawWatchFlags)] = [
      (FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs), .mustScanSubdirectories),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped), .userDropped),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagKernelDropped), .kernelDropped),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged), .rootChanged),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated), .itemCreated),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved), .itemRemoved),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed), .itemRenamed),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified), .itemModified),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemInodeMetaMod), .itemMetadataModified),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemChangeOwner), .itemOwnerChanged),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemXattrMod), .itemXattrModified),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemFinderInfoMod), .itemFinderInfoModified),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemCloned), .itemCloned),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile), .itemIsFile),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir), .itemIsDirectory),
      (FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsSymlink), .itemIsSymlink),
    ]
    var recognizedRawFlags: FSEventStreamEventFlags = 0
    for (rawFlag, mappedFlag) in mappings where rawFlags & rawFlag != 0 {
      recognizedRawFlags |= rawFlag
      flags.insert(mappedFlag)
    }
    if rawFlags & ~recognizedRawFlags != 0 || flags.isEmpty {
      flags.insert(.unknown)
    }
    return flags
  }
}

private final class DefaultGitRepositoryWatchSubscription:
  GitRepositoryWatchSubscription, @unchecked Sendable
{
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome: GitRepositoryWatchStartOutcome
  private let stopBox: GitRepositoryWatchStopBox

  init(
    items: AsyncStream<GitRepositoryWatchItem>,
    startOutcome: GitRepositoryWatchStartOutcome,
    stopBox: GitRepositoryWatchStopBox
  ) {
    self.items = items
    self.startOutcome = startOutcome
    self.stopBox = stopBox
  }

  func stop() {
    stopBox.stop()
  }
}

private final class GitRepositoryWatchStopBox: @unchecked Sendable {
  private let lock = NSLock()
  private var handler: (@Sendable () -> Void)?
  private var stopped = false

  func install(_ handler: @escaping @Sendable () -> Void) {
    lock.lock()
    if stopped {
      lock.unlock()
      handler()
      return
    }
    self.handler = handler
    lock.unlock()
  }

  func stop() {
    lock.lock()
    guard stopped == false else {
      lock.unlock()
      return
    }
    stopped = true
    let handler = handler
    self.handler = nil
    lock.unlock()
    handler?()
  }
}

private final class GitRepositoryWatchTerminationBox: @unchecked Sendable {
  private let lock = NSLock()
  private var handler: (@Sendable () -> Void)?
  private var finished = false

  func install(_ handler: @escaping @Sendable () -> Void) {
    lock.lock()
    if finished {
      lock.unlock()
      handler()
      return
    }
    self.handler = handler
    lock.unlock()
  }

  func finish() {
    lock.lock()
    guard finished == false else {
      lock.unlock()
      return
    }
    finished = true
    let handler = handler
    self.handler = nil
    lock.unlock()
    handler?()
  }
}
