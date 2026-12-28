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
  /// Set by the floating bar: a round glass button with a count badge.
  var floatingDiameter: CGFloat?
  @StateObject private var interaction = ComposerSourceCommentsInteraction()

  var body: some View {
    Button {
      if !inbox.isEmpty { interaction.openSummary() }
    } label: {
      if let floatingDiameter {
        Image(systemName: "bell")
          .font(IbudoTheme.iconFont(size: AppChromeStyle.toolbarIconSize, weight: .medium))
          .foregroundStyle(AppChromeStyle.selectedText)
          .frame(width: floatingDiameter, height: floatingDiameter)
          .contentShape(Circle())
      } else {
        HStack(spacing: 3) {
          Image(systemName: "bell")
            .font(IbudoTheme.iconFont(size: AppChromeStyle.toolbarIconSize, weight: .medium))
          if inbox.count > 0 {
            Text("\(inbox.count)")
              .monospacedDigit()
              .accessibilityIdentifier(Self.countIdentifier)
              .transition(ChromeMotion.fade)
          }
        }
        .foregroundStyle(AppChromeStyle.secondaryText)
        .frame(minWidth: IbudoTheme.scaled(22), minHeight: AppChromeStyle.smallControlHeight)
        .contentShape(Rectangle())
      }
    }
    .buttonStyle(.plain)
    .modifier(FloatingBellGlass(isFloating: floatingDiameter != nil))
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
    .popover(
      isPresented: $interaction.isSummaryPresented,
      arrowEdge: floatingDiameter == nil ? .bottom : .trailing
    ) {
      PaneAttentionPopover(
        inbox: inbox, store: store,
        open: { item in
          interaction.resetSummary()
          if let id = item.noticeID {
            BellStore.shared.open(id, reveal: reveal)
          } else if let paneID = item.paneID {
            reveal(paneID)
          }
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
    case (_, 0): "Notifications"
    case (0, let count): "Notifications · \(count) finished"
    case (let needs, _): "Notifications · \(needs) need you"
    }
  }
}

/// The floating stack draws the count badge above its glass container.
private struct FloatingBellGlass: ViewModifier {
  let isFloating: Bool

  func body(content: Content) -> some View {
    if isFloating {
      content
        .glassEffect(.regular.interactive(), in: Circle())
    } else {
      content
    }
  }
}
