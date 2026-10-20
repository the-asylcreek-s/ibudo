import Foundation

/// Keeps staging boundaries fixed when revealing context joins adjacent displayed hunks.
public struct DiffHunkSection: Identifiable, Sendable {
  public let original: DiffHunk?
  public let displayed: DiffHunk
  public var id: String { original?.hunkID ?? displayed.hunkID }

  public static func sections(displayed: DiffHunk, originals: [DiffHunk]) -> [Self] {
    let matches = originals.filter { original in
      guard let change = original.lines.first(where: { $0.kind == .addition || $0.kind == .deletion }) else { return false }
      return displayed.lines.contains { sameLine($0, change) }
    }
    guard !matches.isEmpty else { return [Self(original: nil, displayed: displayed)] }
    var result: [Self] = []
    for (index, original) in matches.enumerated() {
      let start = index == 0 ? 0 : boundary(original, in: displayed)
      let end = index + 1 < matches.count ? boundary(matches[index + 1], in: displayed) : displayed.lines.count
      guard start < end else { continue }
      let lines = Array(displayed.lines[start..<end])
      let old = lines.compactMap(\.oldLineNumber)
      let new = lines.compactMap(\.newLineNumber)
      let slice = DiffHunk(hunkID: original.hunkID, header: original.header,
        oldRange: DiffRange(start: old.first ?? original.oldRange.start, count: old.count),
        newRange: DiffRange(start: new.first ?? original.newRange.start, count: new.count), lines: lines)
      result.append(Self(original: original, displayed: slice))
    }
    return result
  }

  private static func boundary(_ hunk: DiffHunk, in displayed: DiffHunk) -> Int {
    guard let first = hunk.lines.first else { return displayed.lines.count }
    return displayed.lines.firstIndex { sameLine($0, first) } ?? displayed.lines.count
  }

  private static func sameLine(_ lhs: DiffLine, _ rhs: DiffLine) -> Bool {
    lhs.kind == rhs.kind && lhs.oldLineNumber == rhs.oldLineNumber
      && lhs.newLineNumber == rhs.newLineNumber && lhs.content == rhs.content
  }
}
