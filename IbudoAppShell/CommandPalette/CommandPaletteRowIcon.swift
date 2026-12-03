import IbudoCommands
import SwiftUI

/// One symbol per row kind, or per command category for commands. No per-command glyphs.
enum CommandPaletteRowIcon {
  static func symbol(for row: RootSearchRow) -> String {
    switch row.kind {
    case .ssh: "terminal"
    case .file: "doc"
    case .gitBranch: "arrow.triangle.branch"
    case .comment: "text.bubble"
    case .snippet: "text.alignleft"
    case .pane: "rectangle.split.2x1"
    case .recentLocation: "clock"
    case .diagnostic: "stethoscope"
    case .action: categorySymbol(row.actionCategory ?? ActionCategory(rawValue: row.category))
    }
  }

  /// Tinted tiles mark kinds that are not commands; everything else stays neutral.
  static func tint(for kind: RootSearchResultKind) -> Color? {
    switch kind {
    case .ssh: Color(hex: IbudoTheme.paletteHex(at: 14))
    case .file: Color(hex: IbudoTheme.paletteHex(at: 12))
    case .gitBranch: IbudoTheme.orange
    case .comment: Color(hex: IbudoTheme.paletteHex(at: 13))
    case .action, .snippet, .pane, .recentLocation, .diagnostic: nil
    }
  }

  static func categorySymbol(_ category: ActionCategory?) -> String {
    switch category {
    case .commandPalette, nil: "command"
    case .settings: "gearshape"
    case .workspace: "square.stack"
    case .workspaceTab: "plus.rectangle.on.rectangle"
    case .composer: "text.cursor"
    case .pane: "rectangle.split.2x1"
    case .terminal: "terminal"
    case .ssh: "network"
    case .browser: "globe"
    case .filePreview: "doc.text"
    case .fileTree: "folder"
    case .snippets: "text.alignleft"
    case .git: "arrow.triangle.branch"
    case .diagnostics: "stethoscope"
    case .system: "gearshape.2"
    }
  }
}

struct CommandPaletteRowIconTile: View {
  let row: RootSearchRow

  var body: some View {
    let tint = CommandPaletteRowIcon.tint(for: row.kind)
    Image(systemName: CommandPaletteRowIcon.symbol(for: row))
      .font(.system(size: 11, weight: .medium))
      .foregroundStyle(tint ?? AppChromeStyle.secondaryText)
      .frame(width: 20, height: 20)
      .background(
        (tint ?? IbudoTheme.foreground).opacity(tint == nil ? 0.07 : 0.18),
        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
      )
  }
}
