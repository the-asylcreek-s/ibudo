import Foundation
import IbudoCore

public struct GitUntrackedDiffLoader: Sendable {
  private let files: any GitRepositoryFiles
  private let statisticsCache = UntrackedStatisticsCache()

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
    do {
      let info = try await files.stat(repositoryID: repositoryID, path: path.value)
      guard info.kind == .regular else {
        return fallback(fileID: fileID, path: path.value, reason: info.kind == .symlink ? "symlink" : "unavailable")
      }
      if let byteLimit, info.size > byteLimit {
        // Large binaries such as screenshots keep the binary reason so the sidebar can preview images.
        let head = try? await files.read(
          repositoryID: repositoryID, path: path.value, offset: 0, maxBytes: GitRemoteLimits.chunkBytes)
        guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
        return fallback(fileID: fileID, path: path.value,
          reason: head?.contains(0) == true ? "binary" : "sidebar_preview_limit")
      }
      var data = Data()
      var exceedsLimit = false
      try await files.streamChunks(
        repositoryID: repositoryID, path: path.value, expectedSize: info.size
      ) { chunk in
        guard !Task.isCancelled else { throw GitWorkingTreeDiffError.cancelled }
        if let byteLimit, data.count + chunk.count > byteLimit {
          exceedsLimit = true
          return false
        }
        data.append(chunk)
        return true
      }
      if exceedsLimit {
        return fallback(fileID: fileID, path: path.value, reason: "sidebar_preview_limit")
      }
      return render(data: data, path: path.value, fileID: fileID, lineLimit: lineLimit)
    } catch is CancellationError {
      throw GitWorkingTreeDiffError.cancelled
    } catch GitWorkingTreeDiffError.cancelled {
      throw GitWorkingTreeDiffError.cancelled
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
        return empty
      }
      if let byteLimit, info.size > byteLimit { return nil }
      let signature = info.modTimeNS.map {
        UntrackedStatisticsCache.Signature(size: info.size, modTimeNS: $0, byteLimit: byteLimit)
      }
      if let signature, let cached = statisticsCache.value(for: key, matching: signature) {
        return cached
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
        if let signature { statisticsCache.store(empty, for: key, signature: signature) }
        return empty
      }
      if let lastByte, lastByte != 10 { additions += 1 }
      let counted = DiffStats(additions: additions, deletions: 0)
      if let signature { statisticsCache.store(counted, for: key, signature: signature) }
      return counted
    } catch is CancellationError {
      throw GitWorkingTreeDiffError.cancelled
    } catch GitWorkingTreeDiffError.cancelled {
      throw GitWorkingTreeDiffError.cancelled
    } catch { return empty }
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
    let byteLimit: Int?
  }
  private static let capacity = 4096
  private let lock = NSLock()
  private var entries: [Key: (signature: Signature, stats: DiffStats)] = [:]

  func value(for key: Key, matching signature: Signature) -> DiffStats? {
    lock.withLock {
      guard let entry = entries[key], entry.signature == signature else { return nil }
      return entry.stats
    }
  }

  func store(_ stats: DiffStats, for key: Key, signature: Signature) {
    lock.withLock {
      if entries[key] == nil, entries.count >= Self.capacity { entries.removeAll() }
      entries[key] = (signature, stats)
    }
  }

  func remove(_ key: Key) {
    lock.withLock { _ = entries.removeValue(forKey: key) }
  }
}
