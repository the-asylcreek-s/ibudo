import Foundation

/// Separate, contiguous source revisions reconstructed from a bounded full-context patch.
public struct DiffSyntaxSource: Sendable, Equatable {
  public let oldText: String
  public let newText: String
  private let oldLines: [String]
  private let newLines: [String]

  public init(visible: DiffFile, expanded: DiffFile) throws {
    try DiffContextExpansion(file: visible).validate(expanded)
    guard !expanded.isBinary, let hunks = expanded.hunks, hunks.count == 1 else {
      throw DiffContextExpansion.Failure.limit
    }
    let hunk = hunks[0]
    func source(old: Bool) throws -> [String] {
      let lines = hunk.lines.filter { $0.kind == .context || $0.kind == (old ? .deletion : .addition) }
      let range = old ? hunk.oldRange : hunk.newRange
      guard lines.count == range.count,
        lines.isEmpty ? range.start == 0 : range.start == 1 else { throw DiffContextExpansion.Failure.limit }
      for (index, line) in lines.enumerated() {
        guard (old ? line.oldLineNumber : line.newLineNumber) == index + 1 else {
          throw DiffContextExpansion.Failure.limit
        }
      }
      return lines.map(\.content)
    }
    oldLines = try source(old: true)
    newLines = try source(old: false)
    oldText = oldLines.joined(separator: "\n")
    newText = newLines.joined(separator: "\n")
  }

  public func highlights(old: [NativeSyntaxToken], new: [NativeSyntaxToken]) -> DiffSyntaxHighlights {
    DiffSyntaxHighlights(old: Self.map(old, onto: oldLines), new: Self.map(new, onto: newLines))
  }

  private static func map(_ tokens: [NativeSyntaxToken], onto lines: [String]) -> [DiffSyntaxHighlights.Line] {
    var offset = 0
    var cursor = 0
    return lines.map { content in
      let length = content.utf16.count
      let start = offset
      offset += length + 1
      while cursor < tokens.count, tokens[cursor].offset + tokens[cursor].length <= start { cursor += 1 }
      var index = cursor
      var spans: [NativeSyntaxToken] = []
      while index < tokens.count, tokens[index].offset < start + length {
        let token = tokens[index]
        let lower = max(start, token.offset)
        let upper = min(start + length, token.offset + token.length)
        if lower < upper {
          spans.append(NativeSyntaxToken(offset: lower - start, length: upper - lower, color: token.color))
        }
        index += 1
      }
      return DiffSyntaxHighlights.Line(content: content, tokens: spans)
    }
  }
}

public struct DiffSyntaxHighlights: Sendable {
  fileprivate struct Line: Sendable {
    let content: String
    let tokens: [NativeSyntaxToken]
  }
  fileprivate let old: [Line]
  fileprivate let new: [Line]

  public func tokens(for hunks: [DiffHunk]) -> [String: [NativeSyntaxToken]] {
    var result: [String: [NativeSyntaxToken]] = [:]
    for line in hunks.flatMap(\.lines) where line.kind != .noNewline {
      let side = line.kind == .deletion ? old : new
      guard let number = line.kind == .deletion ? line.oldLineNumber : line.newLineNumber,
        number > 0, number <= side.count, side[number - 1].content == line.content else { continue }
      result[line.lineID] = side[number - 1].tokens
    }
    return result
  }
}
