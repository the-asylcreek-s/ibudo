import Darwin
import Foundation
import os

actor GitReadConcurrencyLimiter {
  private let limit: Int
  private var active = 0
  private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

  init(limit: Int) { self.limit = max(1, limit) }

  func acquire() async -> Bool {
    if Task.isCancelled { return false }
    if active < limit {
      active += 1
      return true
    }
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume(returning: false)
        } else {
          waiters.append((id, continuation))
        }
      }
    } onCancel: {
      Task { await self.cancelWaiter(id: id) }
    }
  }

  private func cancelWaiter(id: UUID) {
    if let index = waiters.firstIndex(where: { $0.id == id }) {
      let waiter = waiters.remove(at: index)
      waiter.continuation.resume(returning: false)
    }
  }

  func release() {
    if !waiters.isEmpty {
      let next = waiters.removeFirst()
      next.continuation.resume(returning: true)
    } else if active > 0 {
      active -= 1
    }
  }
}

enum GitFilterDriverCache {
  fileprivate struct FileStat: Equatable {
    let exists: Bool
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let mtimeSeconds: Int
    let mtimeNanoseconds: Int
    let ctimeSeconds: Int
    let ctimeNanoseconds: Int
  }

  struct Signature: Equatable {
    fileprivate let paths: [String]
    fileprivate let stats: [FileStat]
  }

  private struct Entry {
    let signature: Signature
    let drivers: [String]
  }

  private struct IncludeCheck {
    let fileStat: FileStat
    let hasInclude: Bool
  }

  private static let cache = OSAllocatedUnfairLock<[String: Entry]>(initialState: [:])
  private static let includeCheckCache = OSAllocatedUnfairLock<[String: IncludeCheck]>(
    initialState: [:])
  private static let bypassEnvKeys = [
    "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT", "GIT_CONFIG_GLOBAL",
    "GIT_CONFIG_SYSTEM", "GIT_CONFIG_NOSYSTEM",
  ]
  private static let maxInspectableConfigBytes: off_t = 65_536

  static func signature(
    repoRoot: String,
    environment: [String: String],
    resolvedGitURL: URL?
  ) -> Signature? {
    guard repoRoot.hasPrefix("/"),
      let resolvedGitURL, resolvedGitURL.path.hasPrefix("/")
    else { return nil }
    for key in bypassEnvKeys where environment[key] != nil {
      return nil
    }
    let gitDirPath = (repoRoot as NSString).appendingPathComponent(".git")
    var dirStat = stat()
    guard lstat(gitDirPath, &dirStat) == 0, (dirStat.st_mode & S_IFMT) == S_IFDIR else {
      return nil
    }

    let prefix = resolvedGitURL.deletingLastPathComponent().deletingLastPathComponent()
    var paths: [String] = [
      (gitDirPath as NSString).appendingPathComponent("config"),
      (gitDirPath as NSString).appendingPathComponent("config.worktree"),
      "/etc/gitconfig",
      prefix.appendingPathComponent("share/git-core/gitconfig").path,
      prefix.appendingPathComponent("etc/gitconfig").path,
    ]
    let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 }
    if let home {
      guard home.hasPrefix("/") else { return nil }
      paths.append((home as NSString).appendingPathComponent(".gitconfig"))
    }
    if let xdg = environment["XDG_CONFIG_HOME"].flatMap({ $0.isEmpty ? nil : $0 }) {
      guard xdg.hasPrefix("/") else { return nil }
      paths.append((xdg as NSString).appendingPathComponent("git/config"))
    } else if let home {
      paths.append((home as NSString).appendingPathComponent(".config/git/config"))
    }

    var stats: [FileStat] = []
    stats.reserveCapacity(paths.count)
    for (index, path) in paths.enumerated() {
      guard let fileStat = statRegularOrMissing(path) else { return nil }
      if index == 0, !fileStat.exists { return nil }
      if fileStat.exists {
        guard let hasInclude = fileContainsInclude(path: path, fileStat: fileStat), !hasInclude
        else { return nil }
      }
      stats.append(fileStat)
    }
    return Signature(paths: paths, stats: stats)
  }

  static func lookup(repoRoot: String, signature: Signature) -> [String]? {
    cache.withLock { store in
      guard let entry = store[repoRoot], entry.signature == signature else { return nil }
      return entry.drivers
    }
  }

  static func store(repoRoot: String, signature: Signature, drivers: [String]) {
    cache.withLock { store in
      if store.count >= 256 { store.removeAll(keepingCapacity: true) }
      store[repoRoot] = Entry(signature: signature, drivers: drivers)
    }
  }

  private static func statRegularOrMissing(_ path: String) -> FileStat? {
    var st = stat()
    if stat(path, &st) != 0 {
      guard errno == ENOENT || errno == ENOTDIR else { return nil }
      return FileStat(
        exists: false, device: 0, inode: 0, size: 0,
        mtimeSeconds: 0, mtimeNanoseconds: 0, ctimeSeconds: 0, ctimeNanoseconds: 0)
    }
    guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
    return FileStat(
      exists: true,
      device: st.st_dev,
      inode: st.st_ino,
      size: st.st_size,
      mtimeSeconds: st.st_mtimespec.tv_sec,
      mtimeNanoseconds: st.st_mtimespec.tv_nsec,
      ctimeSeconds: st.st_ctimespec.tv_sec,
      ctimeNanoseconds: st.st_ctimespec.tv_nsec
    )
  }

  private static func fileContainsInclude(path: String, fileStat: FileStat) -> Bool? {
    if let cached = includeCheckCache.withLock({ $0[path] }), cached.fileStat == fileStat {
      return cached.hasInclude
    }
    guard fileStat.size <= maxInspectableConfigBytes,
      let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
      let text = String(data: data, encoding: .utf8)
    else { return nil }
    let hasInclude = text.range(of: "[include", options: .caseInsensitive) != nil
    includeCheckCache.withLock { store in
      if store.count >= 256 { store.removeAll(keepingCapacity: true) }
      store[path] = IncludeCheck(fileStat: fileStat, hasInclude: hasInclude)
    }
    return hasInclude
  }
}

final class GitInputWriter: @unchecked Sendable {
  private let data: Data
  private let handle: FileHandle
  private let group = DispatchGroup()
  private let queue = DispatchQueue(label: "ibudo.git.input-writer")

  init(data: Data, handle: FileHandle) {
    self.data = data
    self.handle = handle
    _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
  }

  func start() {
    group.enter()
    queue.async {
      try? self.handle.write(contentsOf: self.data)
      try? self.handle.close()
      self.group.leave()
    }
  }

  func finish() {
    _ = group.wait(timeout: .now() + 1)
  }
}

final class GitProcessBox: @unchecked Sendable {
  private let lock = NSLock()
  private let wakeSemaphore = DispatchSemaphore(value: 0)
  private let exitSemaphore = DispatchSemaphore(value: 0)
  private var process: Process?
  private var childBox: GitProcessBox?
  private var wasCancelled = false
  private var didExit = false

  var cancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return wasCancelled
  }

  var exited: Bool {
    lock.lock()
    defer { lock.unlock() }
    return didExit
  }

  func markExited() {
    lock.lock()
    didExit = true
    lock.unlock()
    exitSemaphore.signal()
    wakeSemaphore.signal()
  }

  func attachChild(_ child: GitProcessBox) {
    lock.lock()
    childBox = child
    let shouldTerminate = wasCancelled
    lock.unlock()
    if shouldTerminate {
      child.terminate()
    }
  }

  func detachChild(_ child: GitProcessBox) {
    lock.lock()
    if childBox === child {
      childBox = nil
    }
    lock.unlock()
  }

  func set(_ process: Process) {
    lock.lock()
    let shouldTerminate = wasCancelled
    self.process = process
    lock.unlock()
    if shouldTerminate {
      process.terminate()
      wakeSemaphore.signal()
    }
  }

  func terminate() {
    lock.lock()
    wasCancelled = true
    let process = process
    let child = childBox
    lock.unlock()
    child?.terminate()
    process?.terminate()
    wakeSemaphore.signal()
  }

  func waitForWake(until deadline: Date) {
    let remaining = deadline.timeIntervalSinceNow
    guard remaining > 0 else { return }
    _ = wakeSemaphore.wait(timeout: .now() + remaining)
  }

  func waitForExit(until deadline: Date) {
    let remaining = deadline.timeIntervalSinceNow
    guard remaining > 0 else { return }
    _ = exitSemaphore.wait(timeout: .now() + remaining)
  }
}

final class GitBoundedOutputCollector: @unchecked Sendable {
  private let limit: Int
  private let lock = NSLock()
  private var data = Data()
  private var isTruncated = false

  init(limit: Int) {
    self.limit = max(0, limit)
  }

  func append(_ chunk: Data) {
    guard chunk.isEmpty == false else {
      return
    }

    lock.lock()
    defer { lock.unlock() }

    let remaining = limit - data.count
    if remaining > 0 {
      data.append(chunk.prefix(remaining))
    }
    if chunk.count > max(remaining, 0) {
      isTruncated = true
    }
  }

  func snapshot() -> (data: Data, truncated: Bool) {
    lock.lock()
    defer { lock.unlock() }
    return (data, isTruncated)
  }
}

final class GitOutputDrains: @unchecked Sendable {
  private static let sharedQueue = DispatchQueue(
    label: "ibudo.git.output-drain", qos: .userInitiated, attributes: .concurrent)
  private let stdout: FileHandle
  private let stderr: FileHandle
  private let stdoutCollector: GitBoundedOutputCollector
  private let stderrCollector: GitBoundedOutputCollector
  private let group = DispatchGroup()

  init(
    stdout: FileHandle,
    stderr: FileHandle,
    stdoutCollector: GitBoundedOutputCollector,
    stderrCollector: GitBoundedOutputCollector
  ) {
    self.stdout = stdout
    self.stderr = stderr
    self.stdoutCollector = stdoutCollector
    self.stderrCollector = stderrCollector
  }

  func start() {
    drain(stdout, into: stdoutCollector)
    drain(stderr, into: stderrCollector)
  }

  func finish() -> (stdout: (data: Data, truncated: Bool), stderr: (data: Data, truncated: Bool)) {
    _ = group.wait(timeout: .now() + 1)
    return (stdoutCollector.snapshot(), stderrCollector.snapshot())
  }

  private func drain(_ handle: FileHandle, into collector: GitBoundedOutputCollector) {
    group.enter()
    Self.sharedQueue.async {
      while true {
        let chunk = handle.readData(ofLength: 65_536)
        if chunk.isEmpty {
          break
        }
        collector.append(chunk)
      }
      self.group.leave()
    }
  }
}
