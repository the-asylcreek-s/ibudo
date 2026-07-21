import Foundation
import IbudoCore

struct DiffRendererContentNormalizer {
  let budgets: DiffRendererBridgeBudgets
  private let encoder = JSONEncoder()

  func normalized(_ document: DiffDocument) throws -> DiffDocument {
    if document.files.count > budgets.renderPolicy.budget.hardFileCount {
      return try deliveredBounded(hardBounded(document))
    }
    let measurements = measurements(for: document.files)
    let measuredClassification = budgets.renderPolicy.budget.classify(measurements)
    let highlightingAllowed = budgets.renderPolicy.budget.permitsHighlighting(
      sourceBytes: measurements.sourceBytes)
    var remainingFallbackBytes = budgets.renderPolicy.boundedFallbackBytes
    let files = document.files.map { file in
      let changedLines = file.stats.additions + file.stats.deletions
      let deletionHeavy =
        file.stats.deletions >= budgets.deletionHeavyDeletions
        && changedLines > 0
        && file.stats.deletions * 100 >= changedLines * budgets.deletionHeavyPercent
      let normalized = normalized(
        file,
        measuredClassification: measuredClassification,
        deletionHeavy: deletionHeavy,
        highlightingAllowed: highlightingAllowed,
        fallbackBytes: remainingFallbackBytes
      )
      remainingFallbackBytes -= fallbackContentBytes(normalized.fallback)
      return normalized
    }
    return try deliveredBounded(
      DiffDocument(
        documentID: document.documentID,
        sourceKey: document.sourceKey,
        generation: document.generation,
        files: files,
        summary: document.summary,
        renderPolicy: budgets.renderPolicy,
        capabilities: document.capabilities,
        fileRail: document.fileRail,
        changesPane: document.changesPane
      ))
  }

  func fallback(for file: DiffFile, maximumBytes: Int) -> DiffFallback {
    if file.isBinary { return .metadataOnly(reason: "Binary file") }
    let suppliedContent: String?
    let suppliedTotalBytes: Int?
    if case .metadataOnly(let reason)? = file.fallback {
      return .metadataOnly(reason: boundedReason(reason))
    } else if case .unavailable(let reason)? = file.fallback {
      return .unavailable(reason: boundedReason(reason))
    } else if case .boundedRawPatch(let content, _, let totalBytes, _)? = file.fallback {
      suppliedContent = content
      suppliedTotalBytes = totalBytes
    } else {
      suppliedContent = nil
      suppliedTotalBytes = nil
    }
    let bounded =
      suppliedContent.map {
        boundedContent(segments: CollectionOfOne($0), separator: nil, maximumBytes: maximumBytes)
      } ?? boundedContent(file: file, maximumBytes: maximumBytes)
    guard bounded.totalBytes > 0 else { return .metadataOnly(reason: "Content unavailable") }
    guard maximumBytes > 0 else {
      return .metadataOnly(reason: "Content omitted by document safety bound")
    }
    let content = String(decoding: bounded.prefix, as: UTF8.self)
    let totalBytes = max(suppliedTotalBytes ?? bounded.totalBytes, bounded.totalBytes)
    return .boundedRawPatch(
      content: content,
      availableBytes: content.utf8.count,
      totalBytes: totalBytes,
      isTruncated: content.utf8.count < totalBytes
    )
  }

  func fallbackContentBytes(_ fallback: DiffFallback?) -> Int {
    guard case .boundedRawPatch(_, let availableBytes, _, _)? = fallback else { return 0 }
    return availableBytes
  }

  private func deliveredBounded(_ document: DiffDocument) throws -> DiffDocument {
    let hardLimit = max(0, budgets.hardDeliveredDocumentBytes)
    guard ((try? encoder.encode(document).count) ?? Int.max) > hardLimit else { return document }
    let fallback = DiffDocument(
      documentID: document.documentID,
      sourceKey: "unavailable",
      generation: document.generation,
      files: [
        DiffFile(
          fileID: "document-safety-bound",
          displayPath: "Diff content",
          oldDisplayPath: nil,
          status: .unknown,
          stats: DiffStats(additions: 0, deletions: 0),
          language: nil,
          isBinary: false,
          isGenerated: false,
          sizeClass: .unrenderable,
          sizeReasons: [.sourceBytes],
          hunks: nil,
          fallback: .unavailable(reason: "Document exceeded the delivered content safety bound"),
          lane: document.files.first?.lane
        )
      ],
      summary: DiffDocumentSummary(filesChanged: 1, additions: 0, deletions: 0),
      renderPolicy: budgets.renderPolicy,
      capabilities: DiffRendererCapabilities(
        fileAction: document.capabilities.fileAction && hasCurrentFileActions(document.fileRail)
      ),
      fileRail: document.fileRail,
      changesPane: document.changesPane
    )
    guard try encoder.encode(fallback).count <= hardLimit else {
      throw DiffRendererBridgeError.oversizedItem
    }
    return fallback
  }

  private func hasCurrentFileActions(_ fileRail: DiffFileRailSnapshot?) -> Bool {
    fileRail?.rows.contains {
      $0.stageActionID != nil || $0.unstageActionID != nil
    } == true
  }

  private func hardBounded(_ document: DiffDocument) -> DiffDocument {
    let hardFileCount = max(0, budgets.renderPolicy.budget.hardFileCount)
    let omittedFileCount = document.files.count - hardFileCount
    let omission = omittedFileCount == 1 ? "1 file omitted" : "\(omittedFileCount) files omitted"
    let reason = boundedReason(
      "Document has \(document.files.count) files; limit is \(hardFileCount); \(omission)")
    let files = document.files.prefix(hardFileCount).map { file in
      var reasons = file.sizeReasons
      if !reasons.contains(.fileCount) { reasons.append(.fileCount) }
      return DiffFile(
        fileID: file.fileID,
        displayPath: file.displayPath,
        oldDisplayPath: file.oldDisplayPath,
        status: file.status,
        stats: file.stats,
        language: file.language,
        isBinary: file.isBinary,
        isGenerated: file.isGenerated,
        sizeClass: .unrenderable,
        sizeReasons: reasons,
        hunks: nil,
        fallback: .metadataOnly(reason: reason),
        lane: file.lane
      )
    }
    return DiffDocument(
      documentID: document.documentID,
      sourceKey: document.sourceKey,
      generation: document.generation,
      files: files,
      summary: document.summary,
      renderPolicy: budgets.renderPolicy,
      capabilities: document.capabilities,
      fileRail: document.fileRail,
      changesPane: document.changesPane
    )
  }

  private func normalized(
    _ file: DiffFile,
    measuredClassification: DiffSizeClassification,
    deletionHeavy: Bool,
    highlightingAllowed: Bool,
    fallbackBytes: Int
  ) -> DiffFile {
    var sizeClass = measuredClassification.sizeClass
    var reasons = measuredClassification.reasons
    if file.isBinary {
      sizeClass = .unrenderable
      reasons.append(.binary)
    }
    if file.isGenerated {
      if sizeClass == .normal { sizeClass = .large }
      reasons.append(.generated)
    }
    if deletionHeavy {
      if sizeClass == .normal { sizeClass = .large }
      reasons.append(.deletionHeavy)
    }
    if !highlightingAllowed, sizeClass != .unrenderable {
      sizeClass = .large
      reasons.append(.sourceBytes)
    }
    reasons = reasons.reduce(into: []) { unique, reason in
      if !unique.contains(reason) { unique.append(reason) }
    }
    let requiresFallback = sizeClass == .unrenderable
    return DiffFile(
      fileID: file.fileID,
      displayPath: file.displayPath,
      oldDisplayPath: file.oldDisplayPath,
      status: file.status,
      stats: file.stats,
      language: file.language,
      isBinary: file.isBinary,
      isGenerated: file.isGenerated,
      sizeClass: sizeClass,
      sizeReasons: reasons,
      hunks: requiresFallback ? nil : file.hunks,
      fallback: requiresFallback || file.fallback != nil
        ? fallback(for: file, maximumBytes: fallbackBytes) : nil,
      lane: file.lane
    )
  }

  private func measurements(for files: [DiffFile]) -> DiffDocumentMeasurements {
    var sourceBytes = 0
    var lineCount = 0
    var maximumLineBytes = 0
    for file in files {
      for hunk in file.hunks ?? [] {
        for line in hunk.lines {
          let bytes = line.content.utf8.count
          sourceBytes += bytes
          lineCount += 1
          maximumLineBytes = max(maximumLineBytes, bytes)
        }
      }
    }
    return DiffDocumentMeasurements(
      sourceBytes: sourceBytes,
      fileCount: files.count,
      lineCount: lineCount,
      maximumLineBytes: maximumLineBytes
    )
  }

  private func boundedContent<S: Sequence>(
    segments: S,
    separator: String?,
    maximumBytes: Int
  ) -> (prefix: [UInt8], totalBytes: Int) where S.Element == String {
    let limit = max(0, maximumBytes)
    var prefix: [UInt8] = []
    prefix.reserveCapacity(limit)
    var totalBytes = 0
    var isFirst = true
    for segment in segments {
      if !isFirst, let separator {
        append(separator.utf8, to: &prefix, totalBytes: &totalBytes, limit: limit)
      }
      append(segment.utf8, to: &prefix, totalBytes: &totalBytes, limit: limit)
      isFirst = false
    }
    while !prefix.isEmpty, String(bytes: prefix, encoding: .utf8) == nil { prefix.removeLast() }
    return (prefix, totalBytes)
  }

  private func boundedContent(
    file: DiffFile,
    maximumBytes: Int
  ) -> (prefix: [UInt8], totalBytes: Int) {
    let limit = max(0, maximumBytes)
    var prefix: [UInt8] = []
    prefix.reserveCapacity(limit)
    var totalBytes = 0
    var isFirst = true
    for hunk in file.hunks ?? [] {
      for line in hunk.lines {
        if !isFirst { append("\n".utf8, to: &prefix, totalBytes: &totalBytes, limit: limit) }
        append(line.content.utf8, to: &prefix, totalBytes: &totalBytes, limit: limit)
        isFirst = false
      }
    }
    while !prefix.isEmpty, String(bytes: prefix, encoding: .utf8) == nil { prefix.removeLast() }
    return (prefix, totalBytes)
  }

  private func append<C: Collection>(
    _ bytes: C,
    to prefix: inout [UInt8],
    totalBytes: inout Int,
    limit: Int
  ) where C.Element == UInt8 {
    totalBytes += bytes.count
    let remaining = limit - prefix.count
    if remaining > 0 { prefix.append(contentsOf: bytes.prefix(remaining)) }
  }

  private func boundedReason(_ reason: String) -> String {
    let bounded = boundedContent(
      segments: CollectionOfOne(reason), separator: nil, maximumBytes: 256)
    return String(decoding: bounded.prefix, as: UTF8.self)
  }
}
