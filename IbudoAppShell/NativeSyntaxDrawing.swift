import AppKit

/// Supplies colors only for the text being drawn, without mutating TextKit's
/// temporary-attribute store once for every token in the entire document.
@MainActor
final class NativeSyntaxDrawing: NSObject, @preconcurrency NSLayoutManagerDelegate {
  private struct Span {
    let range: NSRange
    let color: NSColor
  }

  private var spans: [Span] = []
  private var textLength = 0
  var onLayoutComplete: (@MainActor (NSLayoutManager, NSTextContainer?, Bool) -> Void)?

  func update(_ ranges: [(NSRange, String)], textLength: Int) {
    self.textLength = textLength
    var colors: [String: NSColor] = [:]
    spans = ranges.map { range, hex in
      let color = colors[hex] ?? NSColor(hex: hex)
      colors[hex] = color
      return Span(range: range, color: color)
    }.sorted { $0.range.location < $1.range.location }
  }

  func layoutManager(_ layoutManager: NSLayoutManager,
    shouldUseTemporaryAttributes attrs: [NSAttributedString.Key: Any] = [:],
    forDrawingToScreen toScreen: Bool, atCharacterIndex index: Int,
    effectiveRange: NSRangePointer?) -> [NSAttributedString.Key: Any]? {
    guard toScreen else { return nil }
    guard !spans.isEmpty, index >= 0, index < textLength else { return attrs }
    var lower = 0
    var upper = spans.count
    while lower < upper {
      let middle = (lower + upper) / 2
      if spans[middle].range.location <= index { lower = middle + 1 } else { upper = middle }
    }
    let previous = lower > 0 ? spans[lower - 1] : nil
    var result = attrs
    let range: NSRange
    if let previous, NSLocationInRange(index, previous.range) {
      result[.foregroundColor] = previous.color
      range = previous.range
    } else {
      let start = previous.map { NSMaxRange($0.range) } ?? 0
      let end = lower < spans.count ? spans[lower].range.location : textLength
      range = NSRange(location: start, length: end - start)
    }
    if let effectiveRange {
      // Keep existing word-change backgrounds and their boundaries intact.
      effectiveRange.pointee = NSIntersectionRange(effectiveRange.pointee, range)
    }
    return result
  }

  func layoutManager(
    _ layoutManager: NSLayoutManager,
    didCompleteLayoutFor textContainer: NSTextContainer?,
    atEnd layoutFinishedFlag: Bool
  ) {
    onLayoutComplete?(layoutManager, textContainer, layoutFinishedFlag)
  }
}
