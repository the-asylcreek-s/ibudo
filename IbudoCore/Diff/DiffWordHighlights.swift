import Foundation

/// Presentation-only UTF-16 ranges. Source text and comment coordinates stay unchanged.
public enum DiffWordHighlights {
  public static func ranges(in hunk: DiffHunk) -> [String: [NSRange]] {
    var result: [String: [NSRange]] = [:]
    var removed: [DiffLine] = []
    var added: [DiffLine] = []
    // Collection diffing is quadratic in the worst case. Fall back to line shading
    // once this hunk's comparison budget is spent, including minified/generated code.
    var budget = 1_000_000
    func flush() {
      defer { removed.removeAll(keepingCapacity: true); added.removeAll(keepingCapacity: true) }
      guard removed.count == added.count else { return }
      for (old, new) in zip(removed, added) {
        guard budget > 0, old.content != new.content,
          let lhs = tokens(old.content), let rhs = tokens(new.content) else { continue }
        let cost = max(1, lhs.count) * max(1, rhs.count)
        guard cost <= budget else { budget = 0; continue }
        budget -= cost
        let changes = rhs.map(\.text).difference(from: lhs.map(\.text))
        var oldRanges: [NSRange] = [], newRanges: [NSRange] = []
        for change in changes {
          switch change {
          case .remove(let offset, _, _): oldRanges.append(lhs[offset].range)
          case .insert(let offset, _, _): newRanges.append(rhs[offset].range)
          }
        }
        if !oldRanges.isEmpty { result[old.lineID] = merged(oldRanges) }
        if !newRanges.isEmpty { result[new.lineID] = merged(newRanges) }
      }
    }
    for line in hunk.lines {
      switch line.kind {
      case .deletion:
        if !added.isEmpty { flush() }
        removed.append(line)
      case .addition:
        if !removed.isEmpty { added.append(line) }
      case .noNewline: continue
      case .context: flush()
      }
    }
    flush()
    return result
  }

  private struct Token {
    var text: String
    var range: NSRange
    let group: Int
  }

  private static func tokens(_ text: String) -> [Token]? {
    guard text.utf16.count <= 4_096 else { return nil }
    var result: [Token] = []
    var offset = 0
    for character in text {
      let value = String(character)
      let length = value.utf16.count
      // Keep identifiers and whitespace runs whole; punctuation and emoji remain
      // individual graphemes so no highlight can split a composed character.
      let group = character.isLetter || character.isNumber || character == "_" ? 1 : character.isWhitespace ? 2 : 0
      if group != 0, result.last?.group == group {
        result[result.count - 1].text += value
        result[result.count - 1].range.length += length
      } else {
        guard result.count < 512 else { return nil }
        result.append(Token(text: value, range: NSRange(location: offset, length: length), group: group))
      }
      offset += length
    }
    return result
  }

  private static func merged(_ ranges: [NSRange]) -> [NSRange] {
    var result: [NSRange] = []
    for range in ranges.sorted(by: { $0.location < $1.location }) {
      if let last = result.last, NSMaxRange(last) == range.location {
        result[result.count - 1].length += range.length
      } else { result.append(range) }
    }
    return result
  }
}
