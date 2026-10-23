import Foundation

/// The changed lines selected within a Git patch section, in the displayed diff's coordinates.
public struct DiffHunkSelection: Sendable {
  public let indices: Set<Int>
  public let oldRange: DiffRange
  public let newRange: DiffRange
  public let additions: Int
  public let deletions: Int

  public init?(hunk: DiffHunk, anchorLine: DiffLine?) {
    let bounds: Range<Int>
    if let anchorLine {
      guard let anchor = hunk.lines.firstIndex(of: anchorLine),
        anchorLine.kind == .addition || anchorLine.kind == .deletion else { return nil }
      var lower = anchor
      var upper = anchor + 1
      while lower > 0 && hunk.lines[lower - 1].kind != .context { lower -= 1 }
      while upper < hunk.lines.count && hunk.lines[upper].kind != .context { upper += 1 }
      bounds = lower..<upper
    } else {
      bounds = hunk.lines.indices
    }
    indices = Set(bounds.filter { hunk.lines[$0].kind == .addition || hunk.lines[$0].kind == .deletion })
    guard !indices.isEmpty else { return nil }
    additions = indices.filter { hunk.lines[$0].kind == .addition }.count
    deletions = indices.filter { hunk.lines[$0].kind == .deletion }.count
    if anchorLine == nil {
      oldRange = hunk.oldRange
      newRange = hunk.newRange
    } else {
      var old = hunk.oldRange.start + (hunk.oldRange.count == 0 ? 1 : 0)
      var new = hunk.newRange.start + (hunk.newRange.count == 0 ? 1 : 0)
      for line in hunk.lines.prefix(bounds.lowerBound) {
        if line.kind == .context || line.kind == .deletion { old += 1 }
        if line.kind == .context || line.kind == .addition { new += 1 }
      }
      // Zero-length ranges use Git's preceding-line position, including 0 at the start of a file.
      oldRange = DiffRange(start: old - (deletions == 0 ? 1 : 0), count: deletions)
      newRange = DiffRange(start: new - (additions == 0 ? 1 : 0), count: additions)
    }
  }
}
