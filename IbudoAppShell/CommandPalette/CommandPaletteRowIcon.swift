import IbudoCommands
import IbudoCore
import SwiftUI

/// One symbol per row kind; commands use a per-action override, else their pane or category icon.
enum CommandPaletteRowIcon {
  static func symbol(for row: RootSearchRow) -> String {
    switch row.kind {
    case .ssh: PaneKind.sshTerminal.symbolName
    case .file: "doc"
    case .gitBranch: "arrow.triangle.branch"
    case .pullRequest: "arrow.triangle.pull"
    case .gitStash: "tray.full"
    case .gitCommit: "smallcircle.filled.circle"
    case .gitRemote: "cloud"
    case .comment: "text.bubble"
    case .snippet: "text.alignleft"
    case .pane: "rectangle.split.2x1"
    case .recentLocation: "clock"
    case .diagnostic: "stethoscope"
    case .scope:
      row.primaryAction.actionID.flatMap(PaletteScopes.scope(actionID:))?.symbol ?? "magnifyingglass"
    case .action:
      actionID(of: row).flatMap(overrideSymbol(for:))
        ?? (isDiffAction(row)
          ? PaneKind.diff.symbolName
          : categorySymbol(row.actionCategory ?? ActionCategory(rawValue: row.category)))
    }
  }

  private static func actionID(of row: RootSearchRow) -> ActionID? {
    row.actionID ?? row.primaryAction.actionID
  }

  private static func isDiffAction(_ row: RootSearchRow) -> Bool {
    guard let id = actionID(of: row)?.rawValue else { return false }
    return id == "git.open_diff_pane" || id.hasPrefix("git.diff_pane.")
  }

  /// Tinted tiles mark kinds that are not commands; everything else stays neutral.
  @MainActor static func tint(for kind: RootSearchResultKind) -> Color? {
    switch kind {
    case .ssh: Color(hex: IbudoTheme.paletteHex(at: 14))
    case .file: Color(hex: IbudoTheme.paletteHex(at: 12))
    case .gitBranch, .pullRequest, .gitStash, .gitCommit, .gitRemote: IbudoTheme.warning
    case .comment: Color(hex: IbudoTheme.paletteHex(at: 13))
    case .action, .snippet, .pane, .recentLocation, .diagnostic, .scope: nil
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
    case .terminal: PaneKind.terminal.symbolName
    case .ssh: PaneKind.sshTerminal.symbolName
    case .browser: PaneKind.browser.symbolName
    case .filePreview: PaneKind.filePreview.symbolName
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
      .font(IbudoTheme.iconFont(size: 11, weight: .medium))
      .foregroundStyle(tint ?? AppChromeStyle.secondaryText)
      .frame(width: IbudoTheme.scaled(20), height: IbudoTheme.scaled(20))
      .background(
        (tint ?? IbudoTheme.foreground).opacity(tint == nil ? 0.07 : 0.18),
        in: RoundedRectangle(cornerRadius: 5, style: .continuous)
      )
  }
}
