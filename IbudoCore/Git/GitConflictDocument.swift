import Foundation

public enum GitConflictResolutionAction: String, Sendable, Equatable, CaseIterable {
  case current
  case incoming
  case both
}

public enum GitConflictDocumentError: Error, Sendable, Equatable {
  case tooLarge
  case notUTF8
  case binary
  case malformedMarkers(line: Int)
  case unknownRegion
  case invalidMarkerWidth
}

/// Ranges are offsets into the document's original bytes and one-based lines.
/// IDs are valid only within the snapshot that produced this region.
public struct GitConflictRegion: Sendable, Equatable, Identifiable {
  public let id: Int
  public let byteRange: Range<Int>
  public let currentRange: Range<Int>
  public let incomingRange: Range<Int>
  public let baseRange: Range<Int>?
  public let lineRange: Range<Int>
  public let currentLineRange: Range<Int>
  public let incomingLineRange: Range<Int>
  public let currentLabel: String?
  public let incomingLabel: String?
}

public struct GitConflictDocument: Sendable, Equatable {
  public let data: Data
  public let regions: [GitConflictRegion]

  public static func parse(
    _ data: Data, byteLimit: Int = GitRemoteLimits.maximumInputBytes, expectedMarkerWidth: Int? = nil
  ) throws -> Self {
    if let expectedMarkerWidth, !(1...1024).contains(expectedMarkerWidth) {
      throw GitConflictDocumentError.invalidMarkerWidth
    }
    guard data.count <= byteLimit else { throw GitConflictDocumentError.tooLarge }
    guard !data.contains(0) else { throw GitConflictDocumentError.binary }
    guard String(data: data, encoding: .utf8) != nil else { throw GitConflictDocumentError.notUTF8 }
    // Data slices may have a nonzero startIndex. All public ranges remain zero-based.
    let bytes = Array(data)
    var regions: [GitConflictRegion] = []
    var pending: Pending?
    var shortCandidates: [Int: Bool] = [:]
    var offset = 0
    var line = 1
    while offset < bytes.count {
      let start = offset
      while offset < bytes.count, bytes[offset] != 10 { offset += 1 }
      let end = offset < bytes.count ? offset + 1 : offset
      var contentEnd = offset
      if contentEnd > start, bytes[contentEnd - 1] == 13 { contentEnd -= 1 }
      if let marker = try marker(in: bytes, range: start..<contentEnd, line: line,
        expectedWidth: expectedMarkerWidth, shortCandidates: &shortCandidates) {
        switch marker.kind {
        case 60:
          guard pending == nil else { throw GitConflictDocumentError.malformedMarkers(line: line) }
          pending = Pending(start: start, line: line, contentStart: end, width: marker.width, label: marker.label)
        case 124:
          guard var block = pending, block.width == marker.width,
            block.baseStart == nil, block.incomingStart == nil
          else { throw GitConflictDocumentError.malformedMarkers(line: line) }
          block.currentEnd = start
          block.currentEndLine = line
          block.baseStart = end
          pending = block
        case 61:
          guard var block = pending, block.width == marker.width, block.incomingStart == nil
          else { throw GitConflictDocumentError.malformedMarkers(line: line) }
          block.currentEnd = block.currentEnd ?? start
          block.currentEndLine = block.currentEndLine ?? line
          block.baseEnd = start
          block.incomingStart = end
          block.incomingLine = line + 1
          pending = block
        default:
          guard let block = pending, block.width == marker.width,
            let currentEnd = block.currentEnd, let currentEndLine = block.currentEndLine,
            let incomingStart = block.incomingStart, let incomingLine = block.incomingLine
          else { throw GitConflictDocumentError.malformedMarkers(line: line) }
          regions.append(GitConflictRegion(
            id: block.start, byteRange: block.start..<end,
            currentRange: block.contentStart..<currentEnd, incomingRange: incomingStart..<start,
            baseRange: block.baseStart.map { $0..<(block.baseEnd ?? start) },
            lineRange: block.line..<(line + 1), currentLineRange: (block.line + 1)..<currentEndLine,
            incomingLineRange: incomingLine..<line,
            currentLabel: block.label, incomingLabel: marker.label))
          pending = nil
        }
      }
      offset = end
      line += 1
    }
    guard pending == nil else { throw GitConflictDocumentError.malformedMarkers(line: line) }
    return Self(data: Data(bytes), regions: regions)
  }

  /// Removes one complete marker block. Kept side bytes include their original line endings.
  public func replacing(regionID: Int, with action: GitConflictResolutionAction) throws -> Data {
    guard let region = regions.first(where: { $0.id == regionID }) else {
      throw GitConflictDocumentError.unknownRegion
    }
    var replacement = Data()
    if action != .incoming { replacement.append(data.subdata(in: region.currentRange)) }
    if action != .current { replacement.append(data.subdata(in: region.incomingRange)) }
    var result = data
    result.replaceSubrange(region.byteRange, with: replacement)
    return result
  }

  private struct Pending {
    let start: Int
    let line: Int
    let contentStart: Int
    let width: Int
    let label: String?
    var currentEnd: Int?
    var currentEndLine: Int?
    var baseStart: Int?
    var baseEnd: Int?
    var incomingStart: Int?
    var incomingLine: Int?
  }

  private struct Marker {
    let kind: UInt8
    let width: Int
    let label: String?
  }

  private static func marker(
    in bytes: [UInt8], range: Range<Int>, line: Int, expectedWidth: Int?,
    shortCandidates: inout [Int: Bool]
  ) throws -> Marker? {
    guard let first = bytes[range].first, [60, 124, 61, 62].contains(first) else { return nil }
    var cursor = range.lowerBound
    while cursor < range.upperBound, bytes[cursor] == first { cursor += 1 }
    let width = cursor - range.lowerBound
    let validSuffix = cursor == range.upperBound || (first != 61 && bytes[cursor] == 32)
    if let expectedWidth {
      if width < min(expectedWidth, 7) {
        // Ordinary Markdown punctuation is content. Only a complete short block is ambiguous.
        if validSuffix {
          switch first {
          case 60: shortCandidates[width] = false
          case 61:
            if shortCandidates[width] != nil { shortCandidates[width] = true }
          case 62:
            if shortCandidates[width] == true { throw GitConflictDocumentError.malformedMarkers(line: line) }
            shortCandidates.removeValue(forKey: width)
          default: break
          }
        }
        return nil
      }
      guard width == expectedWidth else { throw GitConflictDocumentError.malformedMarkers(line: line) }
    } else {
      guard width >= 7 else { return nil }
    }
    // Marker-like lines with invalid suffixes are ambiguous, including literal markers in side content.
    guard validSuffix else {
      throw GitConflictDocumentError.malformedMarkers(line: line)
    }
    let label = cursor < range.upperBound
      ? String(bytes: bytes[(cursor + 1)..<range.upperBound], encoding: .utf8) : nil
    return Marker(kind: first, width: width, label: label)
  }
}
