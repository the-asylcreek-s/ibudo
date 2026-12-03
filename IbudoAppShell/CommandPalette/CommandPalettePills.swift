import IbudoCommands
import IbudoCore
import SwiftUI

enum CommandPaletteContextLabel {
  /// "workspace | surface" for the pill; nil when nothing was captured.
  static func parts(from context: ActionContextSnapshot?) -> (workspace: String?, surface: String?)? {
    guard let context else { return nil }
    let workspace = context.workspace?.name
    let surface = context.selectedOrCurrentPane.map { surfaceName(for: $0.kind) }
    return workspace == nil && surface == nil ? nil : (workspace, surface)
  }

  static func surfaceName(for kind: PaneKind) -> String {
    switch kind {
    case .terminal: "Terminal"
    case .sshTerminal: "SSH"
    case .browser: "Browser"
    case .filePreview: "File"
    case .diff: "Diff"
    case .capturedPanel: "Panel"
    }
  }
}

/// Floating glass pills over the bottom of the list: captured context (or feedback) on the left,
/// the selected row's primary action and the actions affordance on the right.
struct CommandPalettePills: View {
  let model: CommandPaletteRenderModel
  let context: ActionContextSnapshot?

  var body: some View {
    HStack(alignment: .bottom, spacing: 12) {
      leadingPill
      Spacer(minLength: 0)
      trailingPill.layoutPriority(1)
    }
    .padding(.horizontal, CommandPaletteListLayout.pillBottomInset)
    .padding(.bottom, CommandPaletteListLayout.pillBottomInset)
    .allowsHitTesting(false)
  }

  @ViewBuilder
  private var leadingPill: some View {
    if let feedback = model.feedback {
      pill { pillText(feedback) }
    } else if let parts = CommandPaletteContextLabel.parts(from: context) {
      pill {
        if let workspace = parts.workspace { pillText(workspace) }
        if parts.workspace != nil, parts.surface != nil { pillDivider }
        if let surface = parts.surface { pillText(surface, secondary: parts.workspace != nil) }
      }
    }
  }

  @ViewBuilder
  private var trailingPill: some View {
    if model.selectedRow != nil {
      pill {
        pillText(model.bottomPrimaryActionTitle)
        CommandPaletteKeyCap(text: "↵")
        if model.showsActionsAffordance {
          pillDivider
          pillText(model.actionsAffordanceLabel)
          CommandPaletteShortcutKeys(display: ShortcutDisplay(strokes: [model.actionsShortcutKeys]))
        }
      }
    }
  }

  private func pill<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    HStack(spacing: 8, content: content)
      .padding(.horizontal, 12)
      .frame(height: CommandPaletteListLayout.pillHeight)
      .glassEffect(.regular, in: Capsule())
  }

  private func pillText(_ text: String, secondary: Bool = false) -> some View {
    Text(text)
      .font(AppChromeStyle.labelFont(size: 12, weight: .regular))
      .foregroundStyle(secondary ? AppChromeStyle.secondaryText : AppChromeStyle.primaryText)
      .lineLimit(1)
      .truncationMode(.tail)
  }

  private var pillDivider: some View {
    Rectangle().fill(AppChromeStyle.separator).frame(width: 1, height: 12)
  }
}
