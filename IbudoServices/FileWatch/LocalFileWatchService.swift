import CoreServices
import Darwin
import Foundation
import IbudoCore

public enum LocalFileWatchItem: Sendable, Equatable {
  case event(LocalFileWatchEvent)
  case failure(LocalFileWatchFailure)
}

public enum LocalFileWatchSourceItem: Sendable {
  case rawEvent(
    scope: LocalFileWatchScope,
    kind: LocalFileWatchEventKind,
    changedPaths: [String],
    invalidatedDirectories: [String] = []
  )
  case failure(LocalFileWatchFailure)
}

public protocol LocalFileWatchSource: Sendable {
  func stream(for scope: LocalFileWatchScope) async -> AsyncStream<LocalFileWatchSourceItem>
}

public protocol LocalFileWatchSubscription: Sendable {
  var items: AsyncStream<LocalFileWatchItem> { get }
  func stop()
}

public struct LocalFileWatchService: Sendable {
  private let source: any LocalFileWatchSource

  public init(source: any LocalFileWatchSource = ProductionLocalFileWatchSource()) {
    self.source = source
  }

  public func startWatching(_ scope: LocalFileWatchScope) async -> any LocalFileWatchSubscription {
    let sourceStream = await source.stream(for: scope)
    let stopBox = LocalFileWatchStopBox()
    let stream = AsyncStream<LocalFileWatchItem> { continuation in
      let task = Task {
        var generation = LocalFileWatchGeneration.initial
        for await item in sourceStream {
          switch item {
          case .rawEvent(let scope, let kind, let changedPaths, let invalidatedDirectories):
            do {
              generation = generation.next()
              let event = try LocalFileWatchEvent(
                scope: scope,
                kind: kind,
                changedPaths: changedPaths,
                invalidatedDirectories: invalidatedDirectories,
                generation: generation,
                emittedAt: Date()
              )
              continuation.yield(.event(event))
            } catch {
              continuation.yield(.failure(LocalFileWatchFailure(
                scope: scope,
                reason: .streamFailed,
                diagnosticCode: "file_watch.event_invalid_path",
                message: "\(error)"
              )))
            }
          case .failure(let failure):
            continuation.yield(.failure(failure))
          }
        }
        continuation.finish()
      }

      stopBox.install {
        task.cancel()
        continuation.finish()
      }
      continuation.onTermination = { _ in
        stopBox.stop()
      }
    }

    return DefaultLocalFileWatchSubscription(items: stream, stopBox: stopBox)
  }
}

public struct ProductionLocalFileWatchSource: LocalFileWatchSource {
  private let treeSource: any LocalFileWatchSource
  private let previewSource: any LocalFileWatchSource

  public init(
    treeSource: any LocalFileWatchSource = FSEventsLocalFileWatchSource(),
    previewSource: any LocalFileWatchSource = PreviewFileLocalWatchSource()
  ) {
    self.treeSource = treeSource
    self.previewSource = previewSource
  }

  public func stream(for scope: LocalFileWatchScope) async -> AsyncStream<LocalFileWatchSourceItem> {
    switch scope {
    case .treeRoot:
      return await treeSource.stream(for: scope)
    case .previewPane:
      return await previewSource.stream(for: scope)
    }
  }
}

public final class FSEventsLocalFileWatchSource: LocalFileWatchSource, @unchecked Sendable {
  private let lock = NSLock()
  private var activeWatchers: [UUID: FSEventsWatcher] = [:]

  public init() {}

  static func kind(from flags: FSEventStreamEventFlags) -> LocalFileWatchEventKind {
    if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs) != 0
      || flags & FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped) != 0
      || flags & FSEventStreamEventFlags(kFSEventStreamEventFlagKernelDropped) != 0
    {
      return .rescan
    }
    if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated) != 0 {
      return .created
    }
    if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRemoved) != 0 {
      return .removed
    }
    if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0 {
      return .rescan
    }
    if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed) != 0 {
      return .unknown
    }
    if flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemModified) != 0
      || flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemInodeMetaMod) != 0
    {
      return .changed
    }
    return .unknown
  }

  /// More unique paths than this in one callback is a storm: one rescan of the root is cheaper than
  /// routing each path.
  static let maximumBatchPaths = 256

  /// Collapses one FSEvents callback into at most one source item per event kind, instead of one per
  /// path: duplicates are dropped, and a rescan (or a storm) makes the other kinds redundant.
  static func batchedItems(
    scope: LocalFileWatchScope,
    events: [(path: String, flags: FSEventStreamEventFlags)]
  ) -> [LocalFileWatchSourceItem] {
    struct Key: Hashable {
      let kind: LocalFileWatchEventKind
      let path: String
    }
    var kindOrder: [LocalFileWatchEventKind] = []
    var pathsByKind: [LocalFileWatchEventKind: [String]] = [:]
    var seen = Set<Key>()
    var uniquePaths = Set<String>()
    for event in events where !isGitInternalNoise(event.path) {
      let kind = kind(from: event.flags)
      guard seen.insert(Key(kind: kind, path: event.path)).inserted else { continue }
      if pathsByKind[kind] == nil {
        kindOrder.append(kind)
      }
      pathsByKind[kind, default: []].append(event.path)
      uniquePaths.insert(event.path)
    }

    if uniquePaths.count > maximumBatchPaths {
      return rawEvent(scope: scope, kind: .rescan, paths: [scope.watchRootPath]).map { [$0] } ?? []
    }
    if let rescanPaths = pathsByKind[.rescan] {
      return rawEvent(scope: scope, kind: .rescan, paths: rescanPaths).map { [$0] } ?? []
    }
    return kindOrder.compactMap { kind in
      rawEvent(scope: scope, kind: kind, paths: pathsByKind[kind] ?? [])
    }
  }

  /// The source item for the paths the scope accepts, or `nil` if it accepts none.
  private static func rawEvent(
    scope: LocalFileWatchScope,
    kind: LocalFileWatchEventKind,
    paths: [String]
  ) -> LocalFileWatchSourceItem? {
    let accepted = paths.filter { path in
      (try? LocalFileWatchEvent(scope: scope, kind: kind, changedPaths: [path], generation: .initial))
        != nil
    }
    guard !accepted.isEmpty else { return nil }
    return .rawEvent(scope: scope, kind: kind, changedPaths: accepted)
  }

  /// Git writes thousands of object and reflog files per commit or fetch, and the tree never lists them.
  static func isGitInternalNoise(_ path: String) -> Bool {
    for marker in ["/.git/objects", "/.git/logs"] {
      var searchRange = path.startIndex..<path.endIndex
      while let range = path.range(of: marker, range: searchRange) {
        if range.upperBound == path.endIndex || path[range.upperBound] == "/" {
          return true
        }
        searchRange = range.upperBound..<path.endIndex
      }
    }
    return false
  }

  public func stream(for scope: LocalFileWatchScope) async -> AsyncStream<LocalFileWatchSourceItem> {
    AsyncStream { continuation in
      do {
        let id = UUID()
        let watcher = try FSEventsWatcher(scope: scope, continuation: continuation)
        retain(watcher, id: id)
        continuation.onTermination = { _ in
          watcher.stop()
          self.release(id: id)
        }
        watcher.start()
      } catch {
        continuation.yield(.failure(LocalFileWatchFailure(
          scope: scope,
          reason: .startFailed,
          diagnosticCode: "file_watch.start_failed",
          message: "\(error)"
        )))
        continuation.finish()
      }
    }
  }

  private func retain(_ watcher: FSEventsWatcher, id: UUID) {
    lock.lock()
    activeWatchers[id] = watcher
    lock.unlock()
  }

  private func release(id: UUID) {
    lock.lock()
    activeWatchers.removeValue(forKey: id)
    lock.unlock()
  }
}

private final class FSEventsWatcher: @unchecked Sendable {
  private let scope: LocalFileWatchScope
  private let continuation: AsyncStream<LocalFileWatchSourceItem>.Continuation
  private let queue = DispatchQueue(label: "com.ibudo.file-watch.fsevents")
  private let lock = NSLock()
  private var stream: FSEventStreamRef?
  private var stopped = false

  init(
    scope: LocalFileWatchScope,
    continuation: AsyncStream<LocalFileWatchSourceItem>.Continuation
  ) throws {
    self.scope = scope
    self.continuation = continuation

    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: scope.watchRootPath, isDirectory: &isDirectory) else {
      throw CocoaError(.fileNoSuchFile)
    }
    guard isDirectory.boolValue else {
      throw CocoaError(.fileReadUnsupportedScheme)
    }
  }

  func start() {
    var context = FSEventStreamContext(
      version: 0,
      info: Unmanaged.passUnretained(self).toOpaque(),
      retain: nil,
      release: nil,
      copyDescription: nil
    )
    let flags = FSEventStreamCreateFlags(
      kFSEventStreamCreateFlagFileEvents
        | kFSEventStreamCreateFlagUseCFTypes
    )

    guard let stream = FSEventStreamCreate(
      nil,
      { _, info, count, paths, flags, _ in
        guard let info else {
          return
        }
        Unmanaged<FSEventsWatcher>
          .fromOpaque(info)
          .takeUnretainedValue()
          .receive(count: count, paths: paths, flags: flags)
      },
      &context,
      [scope.watchRootPath] as CFArray,
      FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
      0.15,
      flags
    ) else {
      continuation.yield(.failure(LocalFileWatchFailure(
        scope: scope,
        reason: .startFailed,
        diagnosticCode: "file_watch.fsevents_create_failed",
        message: "Unable to create FSEvents stream"
      )))
      continuation.finish()
      return
    }

    lock.lock()
    self.stream = stream
    lock.unlock()

    FSEventStreamSetDispatchQueue(stream, queue)
    guard FSEventStreamStart(stream) else {
      continuation.yield(.failure(LocalFileWatchFailure(
        scope: scope,
        reason: .startFailed,
        diagnosticCode: "file_watch.fsevents_start_failed",
        message: "Unable to start FSEvents stream"
      )))
      stop()
      return
    }
  }

  func stop() {
    lock.lock()
    guard stopped == false else {
      lock.unlock()
      return
    }
    stopped = true
    let existing = stream
    stream = nil
    lock.unlock()

    if let existing {
      FSEventStreamStop(existing)
      FSEventStreamInvalidate(existing)
      FSEventStreamRelease(existing)
    }
    continuation.finish()
  }

  private func receive(
    count: Int,
    paths: UnsafeMutableRawPointer,
    flags: UnsafePointer<FSEventStreamEventFlags>
  ) {
    let pathArray = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
    var events: [(path: String, flags: FSEventStreamEventFlags)] = []
    events.reserveCapacity(count)
    for index in 0..<count {
      if let changedPath = pathArray[index] as? String {
        events.append((changedPath, flags[index]))
      }
    }
    for item in FSEventsLocalFileWatchSource.batchedItems(scope: scope, events: events) {
      continuation.yield(item)
    }
  }
}

public final class PreviewFileLocalWatchSource: LocalFileWatchSource, @unchecked Sendable {
  private let lock = NSLock()
  private var activeWatchers: [UUID: PreviewFileWatcher] = [:]

  public init() {}

  public func stream(for scope: LocalFileWatchScope) async -> AsyncStream<LocalFileWatchSourceItem> {
    AsyncStream { continuation in
      do {
        let id = UUID()
        let watcher = try PreviewFileWatcher(scope: scope, continuation: continuation)
        retain(watcher, id: id)
        continuation.onTermination = { _ in
          watcher.stop()
          self.release(id: id)
        }
        watcher.start()
      } catch {
        continuation.yield(.failure(LocalFileWatchFailure(
          scope: scope,
          reason: .startFailed,
          diagnosticCode: "file_watch.preview_start_failed",
          message: "\(error)"
        )))
        continuation.finish()
      }
    }
  }

  private func retain(_ watcher: PreviewFileWatcher, id: UUID) {
    lock.lock()
    activeWatchers[id] = watcher
    lock.unlock()
  }

  private func release(id: UUID) {
    lock.lock()
    activeWatchers.removeValue(forKey: id)
    lock.unlock()
  }
}

private final class PreviewFileWatcher: @unchecked Sendable {
  private let scope: LocalFileWatchScope
  private let previewScope: LocalFilePreviewWatchScope
  private let continuation: AsyncStream<LocalFileWatchSourceItem>.Continuation
  private let queue = DispatchQueue(label: "com.ibudo.file-watch.preview")
  private let fileManager = FileManager.default
  private var source: DispatchSourceFileSystemObject?
  private var stopped = false
  private var currentWatchIsFile = false
  private var targetExists = false

  init(
    scope: LocalFileWatchScope,
    continuation: AsyncStream<LocalFileWatchSourceItem>.Continuation
  ) throws {
    guard case .previewPane(let previewScope) = scope else {
      throw CocoaError(.fileReadUnsupportedScheme)
    }
    self.scope = scope
    self.previewScope = previewScope
    self.continuation = continuation
  }

  func start() {
    queue.async {
      self.installWatcher()
    }
  }

  func stop() {
    queue.async {
      self.stopOnQueue()
      self.continuation.finish()
    }
  }

  private func installWatcher() {
    guard stopped == false else {
      return
    }

    cancelSource()

    do {
      let target = try nearestExistingWatchTarget()
      let descriptor = Darwin.open(target.path, O_EVTONLY)
      guard descriptor >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ENOENT)
      }

      currentWatchIsFile = target.isFile
      targetExists = target.targetExists
      let eventMask: DispatchSource.FileSystemEvent =
        target.isFile ? [.write, .extend, .attrib, .delete, .rename] : [.write, .delete, .rename]
      let nextSource = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: descriptor,
        eventMask: eventMask,
        queue: queue
      )
      nextSource.setEventHandler { [weak self] in
        self?.handleCurrentEvent()
      }
      nextSource.setCancelHandler {
        Darwin.close(descriptor)
      }
      source = nextSource
      nextSource.resume()
    } catch {
      continuation.yield(.failure(LocalFileWatchFailure(
        scope: scope,
        reason: .startFailed,
        diagnosticCode: "file_watch.preview_start_failed",
        message: "\(error)"
      )))
      stopOnQueue()
      continuation.finish()
    }
  }

  private func handleCurrentEvent() {
    guard stopped == false else {
      return
    }

    let data = source?.data ?? []
    if currentWatchIsFile {
      if data.contains(.delete) || data.contains(.rename) {
        let exists = watchedFileExists()
        targetExists = exists
        emit(exists ? .changed : .removed)
        installWatcher()
      } else {
        emit(.changed)
      }
      return
    }

    let exists = watchedFileExists()
    if exists {
      emit(targetExists ? .changed : .created)
      targetExists = true
      installWatcher()
    } else {
      targetExists = false
      if data.contains(.delete) || data.contains(.rename) {
        installWatcher()
      }
    }
  }

  private func emit(_ kind: LocalFileWatchEventKind) {
    continuation.yield(.rawEvent(
      scope: scope,
      kind: kind,
      changedPaths: [previewScope.watchedFilePath]
    ))
  }

  private func nearestExistingWatchTarget() throws -> (
    path: String,
    isFile: Bool,
    targetExists: Bool
  ) {
    if watchedFileExists() {
      return (previewScope.watchedFilePath, true, true)
    }

    var candidate = parentPath(of: previewScope.watchedFilePath)
    while contains(path: candidate, root: previewScope.recoveryRootPath) {
      var isDirectory: ObjCBool = false
      if fileManager.fileExists(atPath: candidate, isDirectory: &isDirectory), isDirectory.boolValue
      {
        return (candidate, false, false)
      }
      guard candidate != previewScope.recoveryRootPath, candidate != "/" else {
        break
      }
      candidate = parentPath(of: candidate)
    }

    var isDirectory: ObjCBool = false
    guard fileManager.fileExists(atPath: previewScope.recoveryRootPath, isDirectory: &isDirectory),
      isDirectory.boolValue
    else {
      throw CocoaError(.fileNoSuchFile)
    }
    return (previewScope.recoveryRootPath, false, false)
  }

  private func watchedFileExists() -> Bool {
    var isDirectory: ObjCBool = false
    return fileManager.fileExists(atPath: previewScope.watchedFilePath, isDirectory: &isDirectory)
      && isDirectory.boolValue == false
  }

  private func stopOnQueue() {
    guard stopped == false else {
      return
    }
    stopped = true
    cancelSource()
  }

  private func cancelSource() {
    source?.cancel()
    source = nil
  }

  private func contains(path: String, root: String) -> Bool {
    root == "/" || path == root || path.hasPrefix(root + "/")
  }

  private func parentPath(of path: String) -> String {
    let parent = (path as NSString).deletingLastPathComponent
    return parent.isEmpty ? "/" : parent
  }
}

private final class DefaultLocalFileWatchSubscription: LocalFileWatchSubscription, @unchecked Sendable {
  let items: AsyncStream<LocalFileWatchItem>
  private let stopBox: LocalFileWatchStopBox

  init(items: AsyncStream<LocalFileWatchItem>, stopBox: LocalFileWatchStopBox) {
    self.items = items
    self.stopBox = stopBox
  }

  func stop() {
    stopBox.stop()
  }
}

private final class LocalFileWatchStopBox: @unchecked Sendable {
  private let lock = NSLock()
  private var stopHandler: (@Sendable () -> Void)?
  private var stopped = false

  func install(_ stopHandler: @escaping @Sendable () -> Void) {
    lock.lock()
    if stopped {
      lock.unlock()
      stopHandler()
      return
    }
    self.stopHandler = stopHandler
    lock.unlock()
  }

  func stop() {
    lock.lock()
    guard stopped == false else {
      lock.unlock()
      return
    }
    stopped = true
    let handler = stopHandler
    stopHandler = nil
    lock.unlock()
    handler?()
  }
}
