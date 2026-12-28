import IbudoCore
import SwiftUI

/// The inbox rows grouped as Needs you, Finished and Working. Empty groups are left out.
struct PaneAttentionPopover: View {
  static let width: CGFloat = 340
  static let maximumHeight: CGFloat = 360
  static let markSeenIdentifier = "pane-attention-mark-seen"

  let inbox: PaneAttentionInbox
  let store: PaneStatusStore
  let open: (PaneAttentionItem) -> Void
  let pointerEntered: () -> Void
  let pointerExited: () -> Void
  @State private var contentHeight: CGFloat = 0
  /// Set while the pointer is in the list. The list must not get shorter then, so that the next row
  /// moves under the pointer after one is marked as seen.
  @State private var heldHeight: CGFloat?
  /// Keeps the footer's space after its last row was marked, for the same reason.
  @State private var holdsFooter = false

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        // One timeline for every row, so the ages tick together.
        TimelineView(.periodic(from: .now, by: 30)) { context in
          VStack(alignment: .leading, spacing: 0) {
            section("Needs you", rows: inbox.needsYou, now: context.date)
            section("Finished", rows: inbox.finished, now: context.date)
            section("Working", rows: inbox.working, now: context.date)
          }
          .padding(.vertical, 4)
          .onGeometryChange(for: CGFloat.self) {
            $0.size.height
          } action: {
            contentHeight = $0
            heldHeight = heldHeight.map { max($0, contentHeight) }
          }
        }
      }
      .frame(height: min(max(contentHeight, heldHeight ?? 0, 1), Self.maximumHeight))

      if !inbox.finished.isEmpty {
        footer
      } else if holdsFooter {
        footer.hidden()
      }
    }
    .frame(width: Self.width)
    .background(
      ComposerSourceCommentsHoverRegion(
        identifier: "pane-attention-popover-hover",
        pointerEntered: {
          heldHeight = contentHeight
          pointerEntered()
        },
        pointerExited: {
          heldHeight = nil
          holdsFooter = false
          pointerExited()
        }))
  }

  @ViewBuilder
  private var footer: some View {
    Divider()
    Button {
      markSeen(inbox.finished)
    } label: {
      Text("Mark finished as seen")
        .font(AppChromeStyle.labelFont(size: 11))
        .foregroundStyle(IbudoTheme.accent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier(Self.markSeenIdentifier)
    .pointingHandCursor()
  }

  private func markSeen(_ rows: [PaneAttentionInbox.Row]) {
    holdsFooter = heldHeight != nil
    store.requestAcknowledgement(
      of: rows.filter { $0.item.noticeID == nil }.compactMap(\.item.paneID))
    for id in rows.compactMap(\.item.noticeID) { BellStore.shared.markSeen(id) }
  }

  @ViewBuilder
  private func section(_ title: String, rows: [PaneAttentionInbox.Row], now: Date) -> some View {
    if !rows.isEmpty {
      Text(title.uppercased())
        .font(AppChromeStyle.labelFont(size: 10))
        .tracking(0.6)
        .foregroundStyle(AppChromeStyle.tertiaryText)
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 2)
      ForEach(rows, id: \.item.id) { row in
        PaneAttentionRowView(
          row: row, now: now, open: { open(row.item) }, markSeen: { markSeen([row]) })
      }
    }
  }
}

private struct PaneAttentionRowView: View {
  let row: PaneAttentionInbox.Row
  let now: Date
  let open: () -> Void
  /// Offered on finished rows only.
  let markSeen: () -> Void
  @State private var isHovered = false
  @State private var isCheckHovered = false

  private var isFinished: Bool {
    if case .finished = row.item.level { true } else { false }
  }

  var body: some View {
    Button(action: open) {
      HStack(alignment: .top, spacing: 8) {
        PaneStatusGlyph(indicator: row.item.level.indicator)
          .frame(width: IbudoTheme.scaled(14), height: IbudoTheme.scaled(14))
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(row.item.app ?? "Terminal")
              .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
              .foregroundStyle(AppChromeStyle.primaryText)
              .lineLimit(1)
              .layoutPriority(1)
            Text(row.location.path)
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(AppChromeStyle.secondaryText)
              .lineLimit(1)
              .truncationMode(.middle)
            Spacer(minLength: 0)
            Text(row.item.ageLabel(now: now))
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(AppChromeStyle.tertiaryText)
              .opacity(isFinished && isHovered ? 0 : 1)
          }
          if let message = row.item.message, !message.isEmpty {
            Text(message)
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(AppChromeStyle.secondaryText)
              // The reason in ibùdó's own notice is only useful whole.
              .lineLimit(row.item.noticeID == nil ? 1 : 3)
              .multilineTextAlignment(.leading)
              .truncationMode(.tail)
          }
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(isHovered ? AppChromeStyle.selectedTabFill : Color.clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("pane-attention-row-\(row.item.id)")
    .accessibilityActions {
      if isFinished { Button("Mark as seen", action: markSeen) }
    }
    .overlay(alignment: .topTrailing) {
      if isFinished { checkButton }
    }
    .onHover { isHovered = $0 }
    .pointingHandCursor()
  }

  private var checkButton: some View {
    Button(action: markSeen) {
      Image(systemName: "checkmark")
        .font(IbudoTheme.iconFont(size: 11, weight: .semibold))
        .foregroundStyle(
          isCheckHovered ? AppChromeStyle.primaryText : AppChromeStyle.secondaryText
        )
        .frame(width: IbudoTheme.scaled(20), height: IbudoTheme.scaled(20))
        .background(
          isCheckHovered ? AppChromeStyle.selectedTabFill : Color.clear,
          in: RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
        )
        .opacity(isHovered ? 1 : 0)
        // Clickable while invisible: a row that moves under a resting pointer may not be hovered
        // yet, and the click must not fall through and open its pane.
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isCheckHovered = $0 }
    .help("Mark as seen")
    .accessibilityHidden(true)
    .padding(.top, 3)
    .padding(.trailing, 6)
  }
}
