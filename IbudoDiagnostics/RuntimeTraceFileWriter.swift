import Darwin
import Foundation
import OSLog

private let runtimeTraceFileWriterLogger = Logger(subsystem: "com.ibudo.app", category: "diagnostics")

public final class RuntimeTraceFileWriter: @unchecked Sendable {
  private static let queue = DispatchQueue(label: "com.ibudo.diagnostics.runtime-trace", qos: .utility)

  private let traceURL: URL
  private let limits: RuntimeTraceWriterLimits
  private let fileManager: FileManager
  private let lock = NSLock()
  private var pendingLines: [String] = []
  private var flushScheduled = false
  private var droppedLineCount = 0
  private var cumulativeDroppedLineCount = 0
  private var writeState: RuntimeTraceWriterHealth.WriteState = .unknown
  private var lastFailure: RuntimeTraceWriterHealth.Failure?
  private var flushSuspendedForTesting = false

  public init(
    traceURL: URL,
    limits: RuntimeTraceWriterLimits = .default,
    fileManager: FileManager = .default
  ) {
    self.traceURL = traceURL
    self.limits = limits
    self.fileManager = fileManager
  }

  public func enqueue(_ line: String) {
    var shouldSchedule = false
    lock.lock()
    if pendingLines.count >= limits.pendingLineLimit {
      let removedCount = pendingLines.count - limits.pendingLineLimit + 1
      pendingLines.removeFirst(removedCount)
      droppedLineCount += removedCount
      cumulativeDroppedLineCount += removedCount
    }
    pendingLines.append(line)
    if flushSuspendedForTesting {
      lock.unlock()
      return
    }
    if !flushScheduled {
      flushScheduled = true
      shouldSchedule = true
    }
    lock.unlock()

    if shouldSchedule {
      Self.queue.async { [self] in flushPendingLines() }
    }
  }

  public func flush() async {
    await withCheckedContinuation { continuation in
      Self.queue.async { [self] in
        flushPendingLines()
        continuation.resume()
      }
    }
  }

  public func flushForTesting() {
    scheduleFlushIfNeeded()
    Self.queue.sync {}
  }

  public func setFlushSuspendedForTesting(_ suspended: Bool) {
    lock.lock()
    flushSuspendedForTesting = suspended
    lock.unlock()
    if !suspended {
      scheduleFlushIfNeeded()
    }
  }

  public func healthSnapshot() -> RuntimeTraceWriterHealth {
    lock.lock()
    defer { lock.unlock() }
    return RuntimeTraceWriterHealth(
      writeState: writeState, pendingLineCount: pendingLines.count,
      flushScheduled: flushScheduled, cumulativeDroppedLineCount: cumulativeDroppedLineCount,
      lastFailure: lastFailure)
  }

  private func recordFailure(_ failure: RuntimeTraceWriterHealth.Failure) {
    lock.lock()
    lastFailure = failure
    if failure == .write { writeState = .failed }
    lock.unlock()
  }

  public func backlogSnapshotForTesting() -> (pending: Int, dropped: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (pendingLines.count, droppedLineCount)
  }

  public func prune(now: Date = Date(), policy: RuntimeTraceRetentionPolicy) {
    Self.queue.async { [self] in self.pruneRotatedFiles(now: now, policy: policy) }
  }

  public func pruneForTesting(now: Date = Date(), policy: RuntimeTraceRetentionPolicy) {
    prune(now: now, policy: policy)
    Self.queue.sync {}
  }

  private func pruneRotatedFiles(now: Date, policy: RuntimeTraceRetentionPolicy) {
    do {
      try tightenPermissions(at: traceURL)
      let rotatedFiles = try rotatedFilesWithIndex()
      let cutoff = now.addingTimeInterval(-Double(policy.retentionDays) * 24 * 60 * 60)
      for rotatedFile in rotatedFiles {
        let modified = (try? rotatedFile.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
          ?? now
        if modified < cutoff {
          try fileManager.removeItem(at: rotatedFile.url)
        } else {
          try tightenPermissions(at: rotatedFile.url)
        }
      }

      let remainingRotated = try rotatedFilesWithIndex().sorted { $0.index < $1.index }
      for file in remainingRotated.dropFirst(policy.rotatedFileHardLimit) {
        try fileManager.removeItem(at: file.url)
      }
    } catch {
      recordFailure(.prune)
      runtimeTraceFileWriterLogger.warning("runtime_trace.prune.failed \(String(describing: error), privacy: .private)")
    }
  }

  private func pruneRotatedFilesToHardLimit(_ hardLimit: Int) {
    do {
      let remainingRotated = try rotatedFilesWithIndex().sorted { $0.index < $1.index }
      for file in remainingRotated.dropFirst(hardLimit) {
        try fileManager.removeItem(at: file.url)
      }
    } catch {
      recordFailure(.prune)
      runtimeTraceFileWriterLogger.warning("runtime_trace.prune.failed \(String(describing: error), privacy: .private)")
    }
  }

  private func scheduleFlushIfNeeded() {
    var shouldSchedule = false
    lock.lock()
    if !pendingLines.isEmpty, !flushScheduled, !flushSuspendedForTesting {
      flushScheduled = true
      shouldSchedule = true
    }
    lock.unlock()

    if shouldSchedule {
      Self.queue.async { [self] in flushPendingLines() }
    }
  }

  private func flushPendingLines() {
    while true {
      let lines: [String]
      let dropped: Int
      lock.lock()
      if pendingLines.isEmpty {
        flushScheduled = false
        dropped = droppedLineCount
        droppedLineCount = 0
        lock.unlock()
        if dropped > 0 {
          runtimeTraceFileWriterLogger.warning("runtime_trace.lines_dropped count=\(dropped, privacy: .public)")
        }
        return
      }
      lines = pendingLines
      pendingLines.removeAll(keepingCapacity: true)
      lock.unlock()
      append(lines)
    }
  }

  private func append(_ lines: [String]) {
    do {
      try fileManager.createDirectory(at: traceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      var handle = try openActiveFile()
      defer { try? handle.close() }
      try handle.seekToEnd()
      var currentSize = fileSize(at: traceURL)
      for line in lines {
        let data = Data((line + "\n").utf8)
        if currentSize + UInt64(data.count) > UInt64(limits.activeFileMaxBytes) {
          try handle.close()
          try rotate()
          handle = try openActiveFile()
          currentSize = 0
        }
        try handle.write(contentsOf: data)
        currentSize += UInt64(data.count)
      }
      lock.lock()
      writeState = .available
      lock.unlock()
    } catch {
      recordFailure(.write)
      runtimeTraceFileWriterLogger.warning("runtime_trace.write.failed \(String(describing: error), privacy: .private)")
    }
  }

  private func openActiveFile() throws -> FileHandle {
    let descriptor = Darwin.open(traceURL.path, O_WRONLY | O_CREAT | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    guard fchmod(descriptor, 0o600) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    return handle
  }

  private func tightenPermissions(at url: URL) throws {
    guard chmod(url.path, 0o600) == 0 || errno == ENOENT else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  private func rotate() throws {
    let existing = try rotatedFilesWithIndex()
    let sortedExisting = existing.sorted { $0.index > $1.index }
    for rotatedFile in sortedExisting {
      try tightenPermissions(at: rotatedFile.url)
      let shiftedURL = traceURL.appendingPathExtension(String(rotatedFile.index + 1))
      if fileManager.fileExists(atPath: shiftedURL.path) {
        try fileManager.removeItem(at: shiftedURL)
      }
      try fileManager.moveItem(at: rotatedFile.url, to: shiftedURL)
    }
    let firstRotatedURL = traceURL.appendingPathExtension("1")
    if fileManager.fileExists(atPath: traceURL.path) {
      if fileManager.fileExists(atPath: firstRotatedURL.path) {
        try fileManager.removeItem(at: firstRotatedURL)
      }
      try fileManager.moveItem(at: traceURL, to: firstRotatedURL)
    }
    pruneRotatedFilesToHardLimit(limits.rotatedFileHardLimit)
  }

  private func rotatedFilesWithIndex() throws -> [(url: URL, index: Int)] {
    let directory = traceURL.deletingLastPathComponent()
    guard fileManager.fileExists(atPath: directory.path) else { return [] }
    let rotatedSuffixPrefix = "\(traceURL.lastPathComponent)."
    return try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .compactMap { url in
        guard url != traceURL else { return nil }
        let name = url.lastPathComponent
        guard name.hasPrefix(rotatedSuffixPrefix),
              name.count > rotatedSuffixPrefix.count else { return nil }
        let suffix = String(name.dropFirst(rotatedSuffixPrefix.count))
        guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber),
              let index = Int(suffix),
              index > 0 else { return nil }
        return (url: url, index: index)
      }
  }

  private func fileSize(at url: URL) -> UInt64 {
    guard let size = try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber else {
      return 0
    }
    return size.uint64Value
  }
}
