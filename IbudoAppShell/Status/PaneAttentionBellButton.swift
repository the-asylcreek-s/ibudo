import IbudoCore
import SwiftUI

/// What the status bar needs to show the pane attention inbox. The app layer builds the inbox from
/// the panes it can locate and reveals a pane when its row is clicked.
public struct PaneAttentionInputs {
  let inbox: @MainActor () -> PaneAttentionInbox
  let reveal: @MainActor (PaneContentID) -> Void

  public init(
    inbox: @escaping @MainActor () -> PaneAttentionInbox,
    reveal: @escaping @MainActor (PaneContentID) -> Void
  ) {
    self.inbox = inbox
    self.reveal = reveal
  }
}

/// Bell beside the composer button. Hovering it lists every pane that needs the user, has
/// finished or is working, with the same hover behaviour as the composer's comments pill.
struct PaneAttentionBellButton: View {
  static let buttonIdentifier = "status-pane-attention-bell"
  static let countIdentifier = "status-pane-attention-count"
  static let hoverIdentifier = "status-pane-attention-bell-hover"

  let inbox: PaneAttentionInbox
  let reveal: (PaneContentID) -> Void
  var store: PaneStatusStore = .shared
  @StateObject private var interaction = ComposerSourceCommentsInteraction()

  var body: some View {
    let needsYou = inbox.needsYouCount > 0
    Button {
      if !inbox.isEmpty { interaction.openSummary() }
    } label: {
      HStack(spacing: 3) {
        Image(systemName: "bell")
          .font(IbudoTheme.iconFont(size: AppChromeStyle.toolbarIconSize, weight: .medium))
        if inbox.count > 0 {
          Text("\(inbox.count)")
            .monospacedDigit()
            .accessibilityIdentifier(Self.countIdentifier)
        }
      }
      .foregroundStyle(needsYou ? IbudoTheme.warning : AppChromeStyle.secondaryText)
      .padding(.horizontal, 4)
      .frame(minWidth: IbudoTheme.scaled(22), minHeight: AppChromeStyle.smallControlHeight)
      .background(
        needsYou ? IbudoTheme.warning.opacity(0.12) : Color.clear,
        in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(help)
    .accessibilityLabel(help)
    .accessibilityIdentifier(Self.buttonIdentifier)
    .background(
      ComposerSourceCommentsHoverRegion(
        identifier: Self.hoverIdentifier,
        pointerEntered: { if !inbox.isEmpty { interaction.pointerEntered() } },
        pointerExited: interaction.pointerExited)
    )
    .layoutPriority(1)
    .pointingHandCursor()
    .popover(isPresented: $interaction.isSummaryPresented, arrowEdge: .bottom) {
      PaneAttentionPopover(
        inbox: inbox, store: store,
        open: { paneID in
          interaction.resetSummary()
          reveal(paneID)
        },
        pointerEntered: interaction.pointerEntered, pointerExited: interaction.pointerExited)
    }
    .onDisappear(perform: interaction.cancelDismissal)
    .onChange(of: inbox.isEmpty) { _, isEmpty in
      if isEmpty { Task { interaction.resetSummary() } }
    }
  }

  private var help: String {
    switch (inbox.needsYouCount, inbox.count) {
    case (_, 0): "Pane notifications"
    case (0, let count): "Pane notifications · \(count) finished"
    case (let needs, _): "Pane notifications · \(needs) need you"
    }
  }
}
