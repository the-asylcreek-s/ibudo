import Foundation
import IbudoCore

public struct GitUntrackedDiffLoader: Sendable {
  public init() {}

  public func load(
    repoRoot: String,
    path rawPath: String,
    generation: Int,
    fileIndex: Int,
    renderPolicy: DiffRenderPolicy,
    sourceByteLimit: Int? = nil,
    lineLimit: Int? = nil,
    maximumLineBytes: Int? = nil
  ) throws -> DiffFile {
    guard !Task.isCancelled else { throw GitChangesDiffError.cancelled }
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
    guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
      return fallback(fileID: fileID, path: path.value, reason: "unavailable")
    }
    defer { try? handle.close() }
    let byteLimit = max(
      0,
      min(
        sourceByteLimit ?? renderPolicy.budget.hardSourceBytes,
        renderPolicy.budget.hardSourceBytes))
    let hardLineLimit = max(
      0,
      min(
        lineLimit ?? renderPolicy.budget.hardLineCount,
        renderPolicy.budget.hardLineCount))
    let hardMaximumLineBytes = max(
      0,
      min(
        maximumLineBytes ?? renderPolicy.budget.hardMaximumLineBytes,
        renderPolicy.budget.hardMaximumLineBytes))
    var data = Data()
    var completedLines = 0
    var currentLineBytes = 0
    var lastByte: UInt8?
    while true {
      guard !Task.isCancelled else { throw GitChangesDiffError.cancelled }
      let readCount = min(65_536, max(1, byteLimit - data.count + 1))
      let chunk: Data
      do {
        chunk = try handle.read(upToCount: readCount) ?? Data()
      } catch {
        return fallback(fileID: fileID, path: path.value, reason: "unavailable")
      }
      if chunk.isEmpty { break }
      data.append(chunk)
      if data.count > byteLimit {
        return fallback(
          fileID: fileID,
          path: path.value,
          reason: "bounded",
          reasons: [.sourceBytes],
          stats: try statistics(repoRoot: repoRoot, path: path.value)
        )
      }
      for byte in chunk {
        lastByte = byte
        if byte == 10 {
          completedLines += 1
          currentLineBytes = 0
          if completedLines > hardLineLimit {
            return fallback(
              fileID: fileID,
              path: path.value,
              reason: "bounded",
              reasons: [.lineCount],
              stats: try statistics(repoRoot: repoRoot, path: path.value)
            )
          }
        } else {
          currentLineBytes += 1
          if currentLineBytes > hardMaximumLineBytes {
            return fallback(
              fileID: fileID, path: path.value, reason: "bounded",
              reasons: [.maximumLineBytes],
              stats: try statistics(repoRoot: repoRoot, path: path.value))
          }
        }
      }
    }
    if !data.isEmpty, lastByte != 10, completedLines + 1 > hardLineLimit {
      return fallback(
        fileID: fileID,
        path: path.value,
        reason: "bounded",
        reasons: [.lineCount],
        stats: try statistics(repoRoot: repoRoot, path: path.value)
      )
    }
    guard let source = String(data: data, encoding: .utf8),
      !source.contains("\0")
    else {
      return fallback(fileID: fileID, path: path.value, reason: "binary")
    }
    let sourceLines = source.split(separator: "\n", omittingEmptySubsequences: false)
    let lines =
      source.isEmpty
      ? sourceLines.prefix(0)
      : source.hasSuffix("\n") ? sourceLines.dropLast() : sourceLines[...]
    let measurements = DiffDocumentMeasurements(
      sourceBytes: data.count,
      fileCount: 1,
      lineCount: lines.count,
      maximumLineBytes: lines.map { $0.utf8.count }.max() ?? 0
    )
    let classification = renderPolicy.budget.classify(measurements)
    guard classification.sizeClass != .unrenderable else {
      return fallback(
        fileID: fileID,
        path: path.value,
        reason: "bounded",
        reasons: classification.reasons,
        stats: DiffStats(additions: lines.count, deletions: 0)
      )
    }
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
      displayPath: path.value,
      oldDisplayPath: nil,
      status: .added,
      stats: DiffStats(additions: diffLines.count, deletions: 0),
      language: fileURL.pathExtension.isEmpty ? nil : fileURL.pathExtension.lowercased(),
      isBinary: false,
      isGenerated: false,
      sizeClass: classification.sizeClass,
      sizeReasons: classification.reasons,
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
    guard !Task.isCancelled else { throw GitChangesDiffError.cancelled }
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
      guard !Task.isCancelled else { throw GitChangesDiffError.cancelled }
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

  func boundedFallback(
    path: String,
    generation: Int,
    fileIndex: Int,
    reason: DiffSizeReason,
    stats: DiffStats = DiffStats(additions: 0, deletions: 0)
  ) -> DiffFile {
    fallback(
      fileID: "unstaged:\(generation):untracked:\(fileIndex)",
      path: path,
      reason: "bounded",
      reasons: [reason],
      stats: stats
    )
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
