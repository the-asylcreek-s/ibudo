import Foundation
import IbudoCore

public struct GitUntrackedDiffLoader: Sendable {
  private let files: any GitRepositoryFiles
  private let statisticsCache = UntrackedStatisticsCache()
  private let contentCache = UntrackedContentCache()

  public init(files: any GitRepositoryFiles = GitLocalRepositoryFiles()) {
    self.files = files
  }

  public func load(
    repositoryID: GitRepositoryID, path rawPath: String, generation: Int, fileIndex: Int,
    byteLimit: Int? = nil, lineLimit: Int? = nil
  ) async throws -> DiffFile {
    guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
    let fileID = "unstaged:\(generation):untracked:\(fileIndex)"
    guard let path = RepositoryRelativePath(rawValue: rawPath) else {
      return fallback(fileID: fileID, path: "unavailable-untracked-file", reason: "invalid_path")
    }
    let key = UntrackedStatisticsCache.Key(repositoryID: repositoryID, path: path.value)
    do {
      let info = try await files.stat(repositoryID: repositoryID, path: path.value)
      guard info.kind == .regular else {
        statisticsCache.remove(key)
        contentCache.remove(key)
        return fallback(fileID: fileID, path: path.value, reason: info.kind == .symlink ? "symlink" : "unavailable")
      }
      let statSignature = info.modTimeNS.map {
        UntrackedStatisticsCache.Signature(size: info.size, modTimeNS: $0)
      }
      if let statSignature,
        let cached = contentCache.value(
          for: key, matching: statSignature, byteLimit: byteLimit, lineLimit: lineLimit)
      {
        return remapIdentifiers(cached, fileID: fileID)
      }
      if let statSignature, let cachedStats = statisticsCache.value(for: key, matching: statSignature) {
        if cachedStats.isBinary {
          let result = fallback(fileID: fileID, path: path.value, reason: "binary")
          contentCache.store(
            result, rawBytes: 0, for: key, signature: statSignature,
            byteLimit: byteLimit, lineLimit: lineLimit)
          return result
        }
        if let lineLimit, cachedStats.stats.additions > lineLimit {
          let result = fallback(fileID: fileID, path: path.value, reason: "sidebar_preview_limit")
          contentCache.store(
            result, rawBytes: 0, for: key, signature: statSignature,
            byteLimit: byteLimit, lineLimit: lineLimit)
          return result
        }
      }
      if let byteLimit, info.size > byteLimit {
        // Large binaries such as screenshots keep the binary reason so the sidebar can preview images.
        let head = try await files.read(
          repositoryID: repositoryID, path: path.value, offset: 0, maxBytes: GitRemoteLimits.chunkBytes)
        guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
        let isBinary = head.contains(0)
        let result = fallback(
          fileID: fileID, path: path.value,
          reason: isBinary ? "binary" : "sidebar_preview_limit")
        if let statSignature {
          contentCache.store(
            result, rawBytes: 0, for: key, signature: statSignature,
            byteLimit: byteLimit, lineLimit: lineLimit)
        }
        return result
      }
      var data = Data()
      if info.size > 0, info.size <= Int64(byteLimit ?? (16 * 1_024 * 1_024)) {
        data.reserveCapacity(Int(info.size))
      }
      var exceedsByteLimit = false
      var exceedsLineLimit = false
      var isBinary = false
      var newlineCount = 0
      try await files.streamChunks(
        repositoryID: repositoryID, path: path.value, expectedSize: info.size
      ) { chunk in
        guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
        if chunk.contains(0) {
          isBinary = true
          return false
        }
        if let byteLimit, data.count + chunk.count > byteLimit {
          exceedsByteLimit = true
          return false
        }
        if let lineLimit {
          for byte in chunk where byte == 10 {
            newlineCount += 1
            if newlineCount > lineLimit {
              exceedsLineLimit = true
              return false
            }
          }
        }
        data.append(chunk)
        return true
      }
      if isBinary {
        if let statSignature {
          statisticsCache.store(
            UntrackedStatisticsCache.Entry(
              signature: statSignature, stats: DiffStats(additions: 0, deletions: 0), isBinary: true),
            for: key)
        }
        let result = fallback(fileID: fileID, path: path.value, reason: "binary")
        if let statSignature {
          contentCache.store(
            result, rawBytes: 0, for: key, signature: statSignature,
            byteLimit: byteLimit, lineLimit: lineLimit)
        }
        return result
      }
      if exceedsByteLimit || exceedsLineLimit {
        let result = fallback(fileID: fileID, path: path.value, reason: "sidebar_preview_limit")
        if let statSignature {
          contentCache.store(
            result, rawBytes: 0, for: key, signature: statSignature,
            byteLimit: byteLimit, lineLimit: lineLimit)
        }
        return result
      }
      let rendered = render(data: data, path: path.value, fileID: fileID, lineLimit: lineLimit)
      if let statSignature {
        let renderedBinary = rendered.fallback == .metadataOnly(reason: "binary")
        if rendered.fallback == nil || renderedBinary {
          statisticsCache.store(
            UntrackedStatisticsCache.Entry(
              signature: statSignature, stats: rendered.stats, isBinary: renderedBinary),
            for: key)
        }
        contentCache.store(
          rendered, rawBytes: rendered.fallback == nil ? data.count : 0, for: key,
          signature: statSignature, byteLimit: byteLimit, lineLimit: lineLimit)
      }
      return rendered
    } catch is CancellationError {
      throw GitWorkingTreeDiffError.cancelled
    } catch GitWorkingTreeDiffError.cancelled {
      throw GitWorkingTreeDiffError.cancelled
    } catch let error as GitRemoteTransportError where Self.isTransientTransportFailure(error) {
      throw error
    } catch {
      return fallback(fileID: fileID, path: path.value, reason: "unavailable")
    }
  }

  func statistics(repositoryID: GitRepositoryID, path: String) async throws -> DiffStats {
    try await statistics(repositoryID: repositoryID, path: path, byteLimit: nil)
      ?? DiffStats(additions: 0, deletions: 0)
  }

  func statistics(
    repositoryID: GitRepositoryID, path: String, byteLimit: Int?
  ) async throws -> DiffStats? {
    guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
    let empty = DiffStats(additions: 0, deletions: 0)
    do {
      let info = try await files.stat(repositoryID: repositoryID, path: path)
      let key = UntrackedStatisticsCache.Key(repositoryID: repositoryID, path: path)
      guard info.kind == .regular else {
        statisticsCache.remove(key)
        contentCache.remove(key)
        return empty
      }
      if let byteLimit, info.size > byteLimit { return nil }
      let signature = info.modTimeNS.map {
        UntrackedStatisticsCache.Signature(size: info.size, modTimeNS: $0)
      }
      if let signature, let cached = statisticsCache.value(for: key, matching: signature) {
        return cached.stats
      }
      var offset: Int64 = 0
      var additions = 0
      var lastByte: UInt8?
      var exceedsLimit = false
      var isBinary = false
      try await files.streamChunks(
        repositoryID: repositoryID, path: path, expectedSize: info.size
      ) { chunk in
        guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
        if let byteLimit, offset + Int64(chunk.count) > byteLimit {
          exceedsLimit = true
          return false
        }
        if chunk.contains(0) {
          isBinary = true
          return false
        }
        for byte in chunk where byte == 10 { additions += 1 }
        offset += Int64(chunk.count)
        lastByte = chunk.last
        return true
      }
      if exceedsLimit { return nil }
      if isBinary {
        if let signature {
          statisticsCache.store(
            UntrackedStatisticsCache.Entry(signature: signature, stats: empty, isBinary: true),
            for: key)
        }
        return empty
      }
      if let lastByte, lastByte != 10 { additions += 1 }
      let counted = DiffStats(additions: additions, deletions: 0)
      if let signature {
        statisticsCache.store(
          UntrackedStatisticsCache.Entry(signature: signature, stats: counted, isBinary: false),
          for: key)
      }
      return counted
    } catch is CancellationError {
      throw GitWorkingTreeDiffError.cancelled
    } catch GitWorkingTreeDiffError.cancelled {
      throw GitWorkingTreeDiffError.cancelled
    } catch let error as GitRemoteTransportError where Self.isTransientTransportFailure(error) {
      throw error
    } catch { return empty }
  }

  private static func isTransientTransportFailure(_ error: GitRemoteTransportError) -> Bool {
    switch error {
    case .unavailable, .staleContext, .interrupted, .protocolFailure: true
    case .invalidRepository, .tooLarge, .missingGit: false
    }
  }

  private func remapIdentifiers(_ file: DiffFile, fileID: String) -> DiffFile {
    guard file.fileID != fileID else { return file }
    let hunks = file.hunks?.enumerated().map { hunkIndex, hunk in
      let hunkID = "\(fileID):hunk:\(hunkIndex)"
      let lines = hunk.lines.enumerated().map { lineIndex, line in
        DiffLine(
          lineID: "\(hunkID):line:\(lineIndex)",
          kind: line.kind,
          oldLineNumber: line.oldLineNumber,
          newLineNumber: line.newLineNumber,
          content: line.content)
      }
      return DiffHunk(
        hunkID: hunkID, header: hunk.header,
        oldRange: hunk.oldRange, newRange: hunk.newRange, lines: lines)
    }
    return DiffFile(
      fileID: fileID, displayPath: file.displayPath, oldDisplayPath: file.oldDisplayPath,
      status: file.status, stats: file.stats, language: file.language,
      isBinary: file.isBinary, isGenerated: file.isGenerated,
      sizeClass: file.sizeClass, sizeReasons: file.sizeReasons,
      hunks: hunks, fallback: file.fallback, lane: file.lane, loadState: file.loadState)
  }


  public func load(
    repoRoot: String,
    path rawPath: String,
    generation: Int,
    fileIndex: Int
  ) throws -> DiffFile {
    guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
    let fileID = "unstaged:\(generation):untracked:\(fileIndex)"
    guard let path = RepositoryRelativePath(rawValue: rawPath) else {
      return fallback(fileID: fileID, path: "unavailable-untracked-file", reason: "invalid_path")
    }
    let rootURL = URL(fileURLWithPath: repoRoot).resolvingSymlinksInPath().standardizedFileURL
    let candidateURL = rootURL.appendingPathComponent(path.value).standardizedFileURL
    guard contains(candidateURL, in: rootURL),
      let values = try? candidateURL.resourceValues(
        forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    else {
      return fallback(fileID: fileID, path: path.value, reason: "unavailable")
    }
    if values.isSymbolicLink == true {
      return fallback(fileID: fileID, path: path.value, reason: "symlink")
    }
    let fileURL = candidateURL.resolvingSymlinksInPath().standardizedFileURL
    guard contains(fileURL, in: rootURL),
      values.isRegularFile == true
    else {
      return fallback(fileID: fileID, path: path.value, reason: "unavailable")
    }
    guard let data = try? Data(contentsOf: fileURL) else {
      return fallback(fileID: fileID, path: path.value, reason: "unavailable")
    }
    guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
    return render(data: data, path: path.value, fileID: fileID)
  }

  private func render(data: Data, path: String, fileID: String, lineLimit: Int? = nil) -> DiffFile {
    // Classify binaries first: image bytes can hold more newlines than the text line limit.
    guard let source = String(data: data, encoding: .utf8),
      !source.contains("\0")
    else {
      return fallback(fileID: fileID, path: path, reason: "binary")
    }
    if let lineLimit {
      let count = data.reduce(0) { $0 + ($1 == 10 ? 1 : 0) }
        + (data.last.map { $0 == 10 ? 0 : 1 } ?? 0)
      if count > lineLimit {
        return fallback(fileID: fileID, path: path, reason: "sidebar_preview_limit")
      }
    }
    let sourceLines = source.split(separator: "\n", omittingEmptySubsequences: false)
    let lines =
      source.isEmpty
      ? sourceLines.prefix(0)
      : source.hasSuffix("\n") ? sourceLines.dropLast() : sourceLines[...]
    let hunkID = "\(fileID):hunk:0"
    let diffLines = lines.enumerated().map { index, line in
      DiffLine(
        lineID: "\(hunkID):line:\(index)",
        kind: .addition,
        oldLineNumber: nil,
        newLineNumber: index + 1,
        content: String(line)
      )
    }
    return DiffFile(
      fileID: fileID,
      displayPath: path,
      oldDisplayPath: nil,
      status: .added,
      stats: DiffStats(additions: diffLines.count, deletions: 0),
      language: (path as NSString).pathExtension.isEmpty ? nil : (path as NSString).pathExtension.lowercased(),
      isBinary: false,
      isGenerated: false,
      sizeClass: .renderable,
      sizeReasons: [],
      hunks: [
        DiffHunk(
          hunkID: hunkID,
          header: "@@ -0,0 +1,\(diffLines.count) @@",
          oldRange: DiffRange(start: 0, count: 0),
          newRange: DiffRange(start: 1, count: diffLines.count),
          lines: diffLines
        )
      ],
      fallback: nil,
      lane: .unstaged
    )
  }

  private func contains(_ fileURL: URL, in rootURL: URL) -> Bool {
    let root = rootURL.path.hasSuffix("/") ? rootURL.path : rootURL.path + "/"
    return fileURL.path.hasPrefix(root)
  }

  func statistics(repoRoot: String, path rawPath: String) throws -> DiffStats {
    guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
    guard let path = RepositoryRelativePath(rawValue: rawPath) else {
      return DiffStats(additions: 0, deletions: 0)
    }
    let rootURL = URL(fileURLWithPath: repoRoot).resolvingSymlinksInPath().standardizedFileURL
    let candidateURL = rootURL.appendingPathComponent(path.value).standardizedFileURL
    guard contains(candidateURL, in: rootURL),
      let values = try? candidateURL.resourceValues(
        forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
      values.isSymbolicLink != true
    else {
      return DiffStats(additions: 0, deletions: 0)
    }
    let fileURL = candidateURL.resolvingSymlinksInPath().standardizedFileURL
    guard contains(fileURL, in: rootURL), values.isRegularFile == true,
      let handle = try? FileHandle(forReadingFrom: fileURL)
    else {
      return DiffStats(additions: 0, deletions: 0)
    }
    defer { try? handle.close() }
    var additions = 0
    var hasContent = false
    var lastByte: UInt8?
    while true {
      guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
      let chunk = (try? handle.read(upToCount: 65_536)) ?? Data()
      if chunk.isEmpty { break }
      for byte in chunk {
        if byte == 0 { return DiffStats(additions: 0, deletions: 0) }
        hasContent = true
        lastByte = byte
        guard byte == 10 else { continue }
        let result = additions.addingReportingOverflow(1)
        guard !result.overflow else { return DiffStats(additions: 0, deletions: 0) }
        additions = result.partialValue
      }
    }
    if hasContent, lastByte != 10 {
      let result = additions.addingReportingOverflow(1)
      guard !result.overflow else { return DiffStats(additions: 0, deletions: 0) }
      additions = result.partialValue
    }
    return DiffStats(additions: additions, deletions: 0)
  }

  private func fallback(
    fileID: String,
    path: String,
    reason: String,
    reasons: [DiffSizeReason] = [],
    stats: DiffStats = DiffStats(additions: 0, deletions: 0)
  ) -> DiffFile {
    DiffFile(
      fileID: fileID,
      displayPath: path,
      oldDisplayPath: nil,
      status: .added,
      stats: stats,
      language: nil,
      isBinary: false,
      isGenerated: false,
      sizeClass: .unrenderable,
      sizeReasons: reasons,
      hunks: nil,
      fallback: .metadataOnly(reason: reason),
      lane: .unstaged
    )
  }
}

/// Remote untracked files cost a round trip per chunk to count. A refresh that finds the same
/// size and modification time reuses the earlier count instead of streaming the file again.
final class UntrackedStatisticsCache: @unchecked Sendable {
  struct Key: Hashable {
    let repositoryID: GitRepositoryID
    let path: String
  }
  struct Signature: Equatable {
    let size: Int64
    let modTimeNS: Int64
  }
  struct Entry: Equatable {
    let signature: Signature
    let stats: DiffStats
    let isBinary: Bool
  }
  private static let capacity = 4096
  private let lock = NSLock()
  private var entries: [Key: Entry] = [:]

  func value(for key: Key, matching signature: Signature) -> Entry? {
    lock.withLock {
      guard let entry = entries[key], entry.signature == signature else { return nil }
      return entry
    }
  }

  func store(_ entry: Entry, for key: Key) {
    lock.withLock {
      if entries[key] == nil, entries.count >= Self.capacity { entries.removeAll() }
      entries[key] = entry
    }
  }

  func remove(_ key: Key) {
    lock.withLock { _ = entries.removeValue(forKey: key) }
  }
}

/// Bounded cache of rendered untracked files so 5s sidebar and diff-pane revalidation refreshes
/// reuse unchanged files (same size and nanosecond mtime) instead of re-streaming them over SSH.
final class UntrackedContentCache: @unchecked Sendable {
  private struct CacheKey: Hashable {
    let file: UntrackedStatisticsCache.Key
    let byteLimit: Int?
    let lineLimit: Int?
  }
  private struct CachedEntry {
    let signature: UntrackedStatisticsCache.Signature
    let file: DiffFile
    let rawBytes: Int
    var order: UInt64
  }
  private static let maxEntries = 8
  private static let maxBytes = 8 * 1_024 * 1_024
  private let lock = NSLock()
  private var entries: [CacheKey: CachedEntry] = [:]
  private var totalBytes = 0
  private var sequence: UInt64 = 0

  func value(
    for fileKey: UntrackedStatisticsCache.Key,
    matching signature: UntrackedStatisticsCache.Signature,
    byteLimit: Int?, lineLimit: Int?
  ) -> DiffFile? {
    let key = CacheKey(file: fileKey, byteLimit: byteLimit, lineLimit: lineLimit)
    return lock.withLock {
      guard var entry = entries[key], entry.signature == signature else { return nil }
      sequence += 1
      entry.order = sequence
      entries[key] = entry
      return entry.file
    }
  }

  func store(
    _ file: DiffFile, rawBytes: Int, for fileKey: UntrackedStatisticsCache.Key,
    signature: UntrackedStatisticsCache.Signature, byteLimit: Int?, lineLimit: Int?
  ) {
    guard rawBytes <= Self.maxBytes else { return }
    let key = CacheKey(file: fileKey, byteLimit: byteLimit, lineLimit: lineLimit)
    lock.withLock {
      if let existing = entries.removeValue(forKey: key) {
        totalBytes -= existing.rawBytes
      }
      while entries.count >= Self.maxEntries || totalBytes + rawBytes > Self.maxBytes,
        let oldest = entries.min(by: { $0.value.order < $1.value.order })?.key
      {
        if let removed = entries.removeValue(forKey: oldest) {
          totalBytes -= removed.rawBytes
        }
      }
      sequence += 1
      entries[key] = CachedEntry(
        signature: signature, file: file, rawBytes: rawBytes, order: sequence)
      totalBytes += rawBytes
    }
  }

  func remove(_ fileKey: UntrackedStatisticsCache.Key) {
    lock.withLock {
      for key in entries.keys where key.file == fileKey {
        if let removed = entries.removeValue(forKey: key) {
          totalBytes -= removed.rawBytes
        }
      }
    }
  }
}
