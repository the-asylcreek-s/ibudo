import SwiftUI

/// Geometry of the main palette list. Rows and section headers have fixed heights so that
/// selection scrolling can be computed instead of measured.
@MainActor
enum CommandPaletteListLayout {
  @MainActor static var rowHeight: CGFloat { IbudoTheme.scaled(32) }
  @MainActor static var sectionHeaderHeight: CGFloat { IbudoTheme.scaled(24) }
  @MainActor static var listTopPadding: CGFloat { IbudoTheme.scaled(6) }
  static let visibleRowsAbovePills = 8
  static let visibleSectionHeaders = 2
  @MainActor static var pillHeight: CGFloat { IbudoTheme.scaled(30) }
  @MainActor static var pillBottomInset: CGFloat { IbudoTheme.scaled(10) }
  /// Space at the bottom of the list reserved for the floating pills (pill, its inset and breathing room).
  @MainActor static var pillBand: CGFloat { pillHeight + pillBottomInset + IbudoTheme.scaled(20) }
  @MainActor static var searchFieldHeight: CGFloat { IbudoTheme.scaled(50) }
  static let dividerHeight: CGFloat = 1
  @MainActor static var rowHighlightHorizontalInset: CGFloat { IbudoTheme.scaled(8) }
  static let rowHighlightCornerRadius: CGFloat = 8

  @MainActor static var contentAbovePills: CGFloat {
    listTopPadding + sectionHeaderHeight * CGFloat(visibleSectionHeaders)
    + rowHeight * CGFloat(visibleRowsAbovePills)
  }
  @MainActor static var resultsViewportHeight: CGFloat { contentAbovePills + pillBand }
  @MainActor static var paletteHeight: CGFloat {
    searchFieldHeight + dividerHeight + resultsViewportHeight
  }
  @MainActor static var mainPageStep: Int {
    pageStep(viewportHeight: resultsViewportHeight - pillBand, rowHeight: rowHeight)
  }

  static func pageStep(viewportHeight: CGFloat, rowHeight: CGFloat) -> Int {
    max(1, Int(floor(viewportHeight / rowHeight)) - 1)
  }

  /// Total scrollable height, including the band kept free for the pills.
  static func contentHeight(sectionRowCounts: [Int]) -> CGFloat {
    listTopPadding
      + sectionRowCounts.reduce(0) { $0 + sectionHeaderHeight + CGFloat($1) * rowHeight }
      + pillBand
  }

  /// Where a row sits in the content. `revealTop` is the header's top for a section's first row,
  /// so scrolling up brings the header back with it.
  static func rowFrame(
    index: Int, sectionRowCounts: [Int]
  ) -> (top: CGFloat, bottom: CGFloat, revealTop: CGFloat)? {
    guard index >= 0 else { return nil }
    var sectionTop = listTopPadding
    var firstIndex = 0
    for count in sectionRowCounts {
      if index < firstIndex + count {
        let top = sectionTop + sectionHeaderHeight + CGFloat(index - firstIndex) * rowHeight
        let revealTop = index == 0 ? 0 : (index == firstIndex ? sectionTop : top)
        return (top, top + rowHeight, revealTop)
      }
      sectionTop += sectionHeaderHeight + CGFloat(count) * rowHeight
      firstIndex += count
    }
    return nil
  }

  /// The render window follows the scroll offset in steps of this many rows, so scrolling re-renders
  /// the list only every few rows. The overscan must cover this lag.
  static let windowStepRows = 3
  static let windowOverscanRows = 4

  @MainActor static var windowStep: CGFloat { rowHeight * CGFloat(windowStepRows) }

  /// Flat row indices worth materializing at `offset`: the viewport plus an overscan on each side.
  /// Every row has a fixed height, so the rest are replaced by spacers instead of being laid out.
  @MainActor static func renderedRowRange(
    offset: CGFloat,
    sectionRowCounts: [Int],
    viewportHeight: CGFloat = resultsViewportHeight,
    overscan: Int = windowOverscanRows
  ) -> Range<Int> {
    let total = sectionRowCounts.reduce(0, +)
    let clamped = min(max(0, offset), max(0, contentHeight(sectionRowCounts: sectionRowCounts) - viewportHeight))
    var first: Int?
    var end = 0
    for index in 0..<total {
      guard let frame = rowFrame(index: index, sectionRowCounts: sectionRowCounts) else { break }
      if frame.bottom > clamped, frame.top < clamped + viewportHeight {
        first = first ?? index
        end = index + 1
      }
    }
    guard let first else { return 0..<0 }
    return max(0, first - overscan)..<min(total, end + overscan)
  }

  /// Minimal scroll offset that keeps the row inside the viewport and above the pills.
  static func scrollOffset(
    revealing index: Int,
    sectionRowCounts: [Int],
    currentOffset: CGFloat,
    viewportHeight: CGFloat = resultsViewportHeight
  ) -> CGFloat {
    guard let frame = rowFrame(index: index, sectionRowCounts: sectionRowCounts) else {
      return currentOffset
    }
    let visibleHeight = viewportHeight - pillBand
    var target = currentOffset
    if frame.revealTop < currentOffset {
      target = frame.revealTop
    } else if frame.bottom > currentOffset + visibleHeight {
      target = frame.bottom - visibleHeight
    }
    let maxOffset = max(0, contentHeight(sectionRowCounts: sectionRowCounts) - viewportHeight)
    return min(max(0, target), maxOffset)
  }
}
