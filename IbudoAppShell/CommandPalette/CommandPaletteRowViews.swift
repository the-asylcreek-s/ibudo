import IbudoCommands
import SwiftUI

struct CommandPaletteRow: View {
  let row: RootSearchRow
  let isSelected: Bool
  /// While the hints show, rows 1…9 swap their trailing content for the ⌘N digit and later rows show none.
  var showsNumberHints = false
  var numberHint: Int?

  var body: some View {
    HStack(spacing: 10) {
      CommandPaletteRowIconView(row: row)

      HStack(spacing: 8) {
        Text(Self.highlighted(row.title, ranges: row.matchedRanges))
          .font(AppChromeStyle.titleFont(size: 13, weight: .regular))
          .lineLimit(1)
          .layoutPriority(1)

        // Command rows hide the subtitle; it only repeats their category.
        if row.actionCategory == nil, let subtitle = row.subtitle {
          Text(Self.highlighted(subtitle, ranges: row.subtitleRanges))
            .font(AppChromeStyle.bodyFont(size: 12))
            .foregroundStyle(AppChromeStyle.tertiaryText)
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }

      Spacer(minLength: 8)

      CommandPaletteRowTrailing(row: row, showsNumberHints: showsNumberHints, numberHint: numberHint)
    }
    .padding(.horizontal, IbudoTheme.scaled(10))
    .frame(height: CommandPaletteListLayout.rowHeight)
    .background {
      if isSelected {
        let shape = RoundedRectangle(
          cornerRadius: CommandPaletteListLayout.rowHighlightCornerRadius, style: .continuous)
        shape.fill(AppChromeStyle.selectedFill)
        shape.strokeBorder(AppChromeStyle.selectedStroke, lineWidth: 1)
      }
    }
    .padding(.horizontal, CommandPaletteListLayout.rowHighlightHorizontalInset)
    .contentShape(Rectangle())
  }
}

extension CommandPaletteRow {
  /// Matched letters take the primary text colour, in titles and subtitles alike.
  static func highlighted(_ text: String, ranges: [RootSearchMatchRange]) -> AttributedString {
    var attributed = AttributedString(text)
    for range in ranges where range.location + range.length <= text.count {
      let start = attributed.index(attributed.startIndex, offsetByCharacters: range.location)
      let end = attributed.index(start, offsetByCharacters: range.length)
      attributed[start..<end].foregroundColor = AppChromeStyle.primaryText
    }
    return attributed
  }
}

/// Right-hand column of a row: the shortcut as keys, else the row's type label.
struct CommandPaletteRowTrailing: View {
  let row: RootSearchRow
  var showsNumberHints = false
  var numberHint: Int?

  /// Both layers stay mounted so the swap crossfades instead of popping.
  var body: some View {
    ZStack(alignment: .trailing) {
      defaultContent.chromeOpacity(showsNumberHints ? 0 : 1)
      if let numberHint {
        CommandPaletteKeyCap(text: String(numberHint), tint: AppChromeStyle.selectedText)
          .chromeOpacity(showsNumberHints ? 1 : 0)
      }
    }
  }

  @ViewBuilder
  private var defaultContent: some View {
    if let shortcut = row.shortcut {
      CommandPaletteShortcutKeys(display: shortcut)
    } else {
      Text(row.typeLabel)
        .font(AppChromeStyle.labelFont(size: 12, weight: .regular))
        .foregroundStyle(AppChromeStyle.secondaryText)
        .lineLimit(1)
        .fixedSize()
    }
  }
}

public struct CommandPaletteShortcutKeys: View {
  let display: ShortcutDisplay

  public init(display: ShortcutDisplay) {
    self.display = display
  }

  public var body: some View {
    HStack(spacing: 8) {
      ForEach(Array(display.strokes.enumerated()), id: \.offset) { strokeIndex, keys in
        HStack(spacing: 3) {
          ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
            CommandPaletteKeyCap(
              text: key, isLeader: display.isLeaderSequence && strokeIndex == 0)
          }
        }
      }
    }
    .fixedSize()
  }
}

struct CommandPaletteKeyCap: View {
  let text: String
  var isLeader = false
  /// Overrides the text, fill and border colours; used by the ⌘N row-number hints.
  var tint: Color?

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
    Text(text)
      // Some fonts draw ↩ like the arrow that means undo.
      .font(
        text == "↩"
          ? IbudoTheme.iconFont(size: 10.5) : AppChromeStyle.labelFont(size: 10.5, weight: .regular)
      )
      .foregroundStyle(
        tint ?? (isLeader ? AppChromeStyle.primaryText : AppChromeStyle.secondaryText)
      )
      .lineLimit(1)
      .padding(.horizontal, 4)
      .frame(
        minWidth: IbudoTheme.scaled(17), minHeight: IbudoTheme.scaled(17),
        maxHeight: IbudoTheme.scaled(17))
      .background(
        tint?.opacity(0.12)
          ?? (isLeader ? IbudoTheme.accent.opacity(0.22) : IbudoTheme.foreground.opacity(0.05)),
        in: shape
      )
      .overlay {
        shape.strokeBorder(
          tint?.opacity(0.45)
            ?? (isLeader ? IbudoTheme.accent.opacity(0.5) : IbudoTheme.foreground.opacity(0.16)),
          lineWidth: 1)
      }
  }
}
