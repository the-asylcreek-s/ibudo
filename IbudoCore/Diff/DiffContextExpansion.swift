import Foundation

/// Reveals only the requested gap from a larger Git patch. Hidden gaps remain separate hunks.
public struct DiffContextExpansion: Sendable {
  public struct Gap: Equatable, Sendable, Identifiable {
    public let beforeHunk: Int?
    public let afterHunk: Int?
    public let count: Int?
    public var id: String { "\(beforeHunk.map(String.init) ?? "start"):\(afterHunk.map(String.init) ?? "end")" }
  }

  public enum Direction: Sendable { case above, below, all }
  public enum Failure: Error { case changed, limit }

  public private(set) var file: DiffFile
  public private(set) var contextLines = 3
  private var hasMoreAfter: Bool

  public init(file: DiffFile) {
    self.file = file
    hasMoreAfter = Self.trailingContext(file) >= 3
  }

  public var gaps: [Gap] {
    let hunks = file.hunks ?? []
    var result: [Gap] = []
    for (index, hunk) in hunks.enumerated() {
      let previous = index > 0 ? hunks[index - 1] : nil
      let oldEnd = previous.map { Self.end($0.oldRange) } ?? 1
      let newEnd = previous.map { Self.end($0.newRange) } ?? 1
      let count = min(Self.start(hunk.oldRange) - oldEnd, Self.start(hunk.newRange) - newEnd)
      if count > 0 {
        result.append(Gap(beforeHunk: index > 0 ? index - 1 : nil, afterHunk: index, count: count))
      }
    }
    if hasMoreAfter, !hunks.isEmpty {
      result.append(Gap(beforeHunk: hunks.count - 1, afterHunk: nil, count: nil))
    }
    return result
  }

  public func requestedContext(for gap: Gap, direction: Direction) -> Int {
    min(10_000, contextLines + (direction == .all ? min(gap.count ?? 20, 1_000) : 20))
  }

  public mutating func reveal(_ gap: Gap, direction: Direction, from fetched: DiffFile, contextLines: Int) throws {
    guard gaps.contains(gap) else { throw Failure.changed }
    try validate(fetched)
    let fetchedHunks = fetched.hunks ?? []
    let visible = file.hunks?.flatMap(\.lines) ?? []

    var included = Set(visible.map(Key.init))
    let count = direction == .all ? min(gap.count ?? 20, 1_000) : min(gap.count ?? 20, 20)
    let fromAbove = direction != .above && gap.beforeHunk != nil
    let anchorHunk = file.hunks?[fromAbove ? gap.beforeHunk! : gap.afterHunk!]
    let anchor = fromAbove ? anchorHunk?.lines.last : anchorHunk?.lines.first
    guard let anchor,
      let hunk = fetchedHunks.first(where: { $0.lines.contains { Key($0) == Key(anchor) } }),
      let index = hunk.lines.firstIndex(where: { Key($0) == Key(anchor) })
    else { throw Failure.changed }
    let revealed = fromAbove
      ? Array(hunk.lines.dropFirst(index + 1).prefix(count))
      : Array(hunk.lines.prefix(index).suffix(count))
    guard revealed.allSatisfy({ $0.kind == .context || $0.kind == .noNewline }) else { throw Failure.changed }
    included.formUnion(revealed.map(Key.init))

    var hunks: [DiffHunk] = []
    for hunk in fetchedHunks {
      var segment: [DiffLine] = []
      for line in hunk.lines {
        if included.contains(Key(line)) {
          segment.append(line)
        } else if !segment.isEmpty {
          hunks.append(Self.hunk(segment, fallback: hunk))
          segment = []
        }
      }
      if !segment.isEmpty { hunks.append(Self.hunk(segment, fallback: hunk)) }
    }
    self.contextLines = contextLines
    hasMoreAfter = Self.trailingContext(fetched) >= contextLines
      || hunks.last?.lines.last.map(Key.init) != fetchedHunks.last?.lines.last.map(Key.init)
    file = DiffFile(fileID: file.fileID, displayPath: file.displayPath, oldDisplayPath: file.oldDisplayPath,
      status: file.status, stats: file.stats, language: file.language, isBinary: file.isBinary,
      isGenerated: file.isGenerated, sizeClass: file.sizeClass, sizeReasons: file.sizeReasons,
      hunks: hunks, fallback: nil, lane: file.lane)
  }

  public func remapSelection(_ selection: DiffSelectionAnchor, to fetched: DiffFile) throws -> DiffSelectionAnchor {
    try validate(fetched)
    let visible = file.hunks?.flatMap(\.lines) ?? []
    let available = fetched.hunks?.flatMap(\.lines) ?? []
    func remap(_ anchor: DiffLineAnchor) throws -> DiffLineAnchor {
      guard anchor.fileID == file.fileID,
        let original = visible.first(where: { $0.lineID == anchor.lineID }),
        let line = available.first(where: { Key($0) == Key(original) }) else { throw Failure.changed }
      return DiffLineAnchor(fileID: fetched.fileID, lineID: line.lineID, side: anchor.side, offset: anchor.offset)
    }
    return try DiffSelectionAnchor(start: remap(selection.start), end: remap(selection.end))
  }

  public func validate(_ fetched: DiffFile) throws {
    guard fetched.fileID == file.fileID, fetched.lane == file.lane,
      fetched.displayPath == file.displayPath, fetched.oldDisplayPath == file.oldDisplayPath,
      fetched.status == file.status else { throw Failure.changed }
    guard fetched.fallback == nil, let fetchedHunks = fetched.hunks else { throw Failure.limit }
    let visible = file.hunks?.flatMap(\.lines) ?? []
    let available = fetchedHunks.flatMap(\.lines)
    let changes: (DiffLine) -> Bool = { $0.kind == .addition || $0.kind == .deletion }
    guard visible.filter(changes).map(Key.init) == available.filter(changes).map(Key.init),
      Set(visible.map(Key.init)).isSubset(of: Set(available.map(Key.init)))
    else { throw Failure.changed }

  }

  private struct Key: Hashable {
    let kind: String
    let old: Int?
    let new: Int?
    let content: String
    init(_ line: DiffLine) {
      kind = line.kind.rawValue; old = line.oldLineNumber; new = line.newLineNumber; content = line.content
    }
  }

  private static func start(_ range: DiffRange) -> Int { range.start + (range.count == 0 ? 1 : 0) }
  private static func end(_ range: DiffRange) -> Int { range.start + max(1, range.count) }

  private static func trailingContext(_ file: DiffFile) -> Int {
    (file.hunks?.last?.lines ?? []).filter { $0.kind != .noNewline }.reversed()
      .prefix { $0.kind == .context }.count
  }

  private static func hunk(_ lines: [DiffLine], fallback: DiffHunk) -> DiffHunk {
    let oldNumbers = lines.compactMap(\.oldLineNumber)
    let newNumbers = lines.compactMap(\.newLineNumber)
    let old = DiffRange(start: oldNumbers.first ?? fallback.oldRange.start, count: oldNumbers.count)
    let new = DiffRange(start: newNumbers.first ?? fallback.newRange.start, count: newNumbers.count)
    return DiffHunk(hunkID: lines.first!.lineID,
      header: "@@ -\(old.start),\(old.count) +\(new.start),\(new.count) @@",
      oldRange: old, newRange: new, lines: lines)
  }
}
