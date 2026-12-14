import Darwin
import Foundation
import OSLog

private let runtimeTraceFileWriterLogger = Logger(subsystem: "com.ibudo.app", category: "diagnostics")

public final class RuntimeTraceFileWriter: @unchecked Sendable {
  private static let queue = DispatchQueue(label: "com.ibudo.diagnostics.runtime-trace", qos: .utility)
  /// Rendered lines wait this long to share one write; `flush()` and rotation do not wait.
  private static let writeBatchInterval: DispatchTimeInterval = .milliseconds(150)
  private static let writeBufferByteLimit = 256 * 1_024

  private enum Pending {
    case line(String)
    case record(RuntimeTraceSpanRecord)
  }

  private let traceURL: URL
  private let limits: RuntimeTraceWriterLimits
  private let fileManager: FileManager
  private let renderer = RuntimeTraceLineRenderer()
  private let lock = NSLock()
  private var pending: [Pending] = []
  private var drainScheduled = false
  private var writePending = false
  private var droppedLineCount = 0
  private var cumulativeDroppedLineCount = 0
  private var writeState: RuntimeTraceWriterHealth.WriteState = .unknown
  private var lastFailure: RuntimeTraceWriterHealth.Failure?
  private var flushSuspendedForTesting = false

  // Confined to `queue`.
  private var handle: FileHandle?
  private var activeSize: UInt64 = 0
  private var writeBuffer: [Data] = []
  private var writeBufferBytes = 0
  private var writeTimerScheduled = false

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
    append(.line(line))
  }

  /// Sanitizing and encoding happen on the writer's queue, not on the caller's thread.
  public func enqueue(record: RuntimeTraceSpanRecord) {
    append(.record(record))
  }

  private func append(_ entry: Pending) {
    var shouldSchedule = false
    lock.lock()
    if pending.count >= limits.pendingLineLimit {
      let removedCount = pending.count - limits.pendingLineLimit + 1
      pending.removeFirst(removedCount)
      droppedLineCount += removedCount
      cumulativeDroppedLineCount += removedCount
    }
    pending.append(entry)
    if !flushSuspendedForTesting, !drainScheduled {
      drainScheduled = true
      shouldSchedule = true
    }
    lock.unlock()

    if shouldSchedule {
      Self.queue.async { [self] in drainPending() }
    }
  }

  /// Renders and writes everything queued so far before returning.
  public func flush() async {
    await withCheckedContinuation { continuation in
      Self.queue.async { [self] in
        drainPending()
        writeBuffered()
        continuation.resume()
      }
    }
  }

  public func flushForTesting() {
    scheduleDrainIfNeeded()
    Self.queue.sync { writeBuffered() }
  }

  public func setFlushSuspendedForTesting(_ suspended: Bool) {
    lock.lock()
    flushSuspendedForTesting = suspended
    lock.unlock()
    if !suspended {
      scheduleDrainIfNeeded()
    }
  }

  public func healthSnapshot() -> RuntimeTraceWriterHealth {
    lock.lock()
    defer { lock.unlock() }
    return RuntimeTraceWriterHealth(
      writeState: writeState, pendingLineCount: pending.count,
      flushScheduled: drainScheduled || writePending, cumulativeDroppedLineCount: cumulativeDroppedLineCount,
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
    return (pending.count, droppedLineCount)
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

  private func scheduleDrainIfNeeded() {
    var shouldSchedule = false
    lock.lock()
    if !pending.isEmpty, !drainScheduled, !flushSuspendedForTesting {
      drainScheduled = true
      shouldSchedule = true
    }
    lock.unlock()

    if shouldSchedule {
      Self.queue.async { [self] in drainPending() }
    }
  }

  /// Moves queued entries into the write buffer, then lets the batch timer (or a full buffer)
  /// decide when they reach the file.
  private func drainPending() {
    while true {
      let entries: [Pending]
      lock.lock()
      if pending.isEmpty {
        drainScheduled = false
        let dropped = droppedLineCount
        droppedLineCount = 0
        lock.unlock()
        if dropped > 0 {
          runtimeTraceFileWriterLogger.warning("runtime_trace.lines_dropped count=\(dropped, privacy: .public)")
        }
        break
      }
      entries = pending
      pending.removeAll(keepingCapacity: true)
      writePending = true
      lock.unlock()
      for entry in entries {
        let line: String
        switch entry {
        case .line(let text): line = text
        case .record(let record): line = renderer.line(for: record)
        }
        let data = Data((line + "\n").utf8)
        writeBuffer.append(data)
        writeBufferBytes += data.count
      }
    }
    if writeBufferBytes >= Self.writeBufferByteLimit {
      writeBuffered()
    } else if !writeBuffer.isEmpty, !writeTimerScheduled {
      writeTimerScheduled = true
      Self.queue.asyncAfter(deadline: .now() + Self.writeBatchInterval) { [self] in
        writeTimerScheduled = false
        writeBuffered()
      }
    }
  }

  private func writeBuffered() {
    guard !writeBuffer.isEmpty else { return }
    let chunks = writeBuffer
    writeBuffer.removeAll(keepingCapacity: true)
    writeBufferBytes = 0
    lock.lock()
    writePending = false
    lock.unlock()
    do {
      try fileManager.createDirectory(at: traceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      var active = try currentHandle()
      var batch = Data()
      for data in chunks {
        if activeSize + UInt64(data.count) > UInt64(limits.activeFileMaxBytes) {
          try active.write(contentsOf: batch)
          batch.removeAll(keepingCapacity: true)
          closeHandle()
          try rotate()
          active = try currentHandle()
        }
        batch.append(data)
        activeSize += UInt64(data.count)
      }
      try active.write(contentsOf: batch)
      lock.lock()
      writeState = .available
      lock.unlock()
    } catch {
      closeHandle()
      recordFailure(.write)
      runtimeTraceFileWriterLogger.warning("runtime_trace.write.failed \(String(describing: error), privacy: .private)")
    }
  }

  /// The open handle, reopened when the file at the trace path is no longer the one it holds.
  private func currentHandle() throws -> FileHandle {
    if let handle {
      var onDisk = stat()
      var held = stat()
      if stat(traceURL.path, &onDisk) == 0, fstat(handle.fileDescriptor, &held) == 0,
        onDisk.st_dev == held.st_dev, onDisk.st_ino == held.st_ino
      {
        return handle
      }
      closeHandle()
    }
    let opened = try openActiveFile()
    activeSize = try opened.seekToEnd()
    handle = opened
    return opened
  }

  private func closeHandle() {
    try? handle?.close()
    handle = nil
    activeSize = 0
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
}
