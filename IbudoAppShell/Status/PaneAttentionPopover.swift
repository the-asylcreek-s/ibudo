import IbudoCore
import SwiftUI

/// The inbox rows grouped as Needs you, Finished and Working. Empty groups are left out.
struct PaneAttentionPopover: View {
  static let width: CGFloat = 340
  static let maximumHeight: CGFloat = 360
  static let markSeenIdentifier = "pane-attention-mark-seen"

  let inbox: PaneAttentionInbox
  let store: PaneStatusStore
  let open: (PaneContentID) -> Void
  let pointerEntered: () -> Void
  let pointerExited: () -> Void
  @State private var contentHeight: CGFloat = 0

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
          }
        }
      }
      .frame(height: min(max(contentHeight, 1), Self.maximumHeight))

      if !inbox.finished.isEmpty {
        Divider()
        Button {
          store.requestAcknowledgement(
            of: inbox.finished.filter { $0.item.gitRunID == nil }.map(\.item.paneID))
          GitRunStore.shared.markSeen()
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
    }
    .frame(width: Self.width)
    .background(
      ComposerSourceCommentsHoverRegion(
        identifier: "pane-attention-popover-hover",
        pointerEntered: pointerEntered, pointerExited: pointerExited))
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
          row: row, now: now,
          open: {
            open(row.item.paneID)
            if let run = row.item.gitRunID { GitRunStore.shared.markSeen(run) }
          })
      }
    }
  }
}

private struct PaneAttentionRowView: View {
  let row: PaneAttentionInbox.Row
  let now: Date
  let open: () -> Void
  @State private var isHovered = false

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
          }
          if let message = row.item.message, !message.isEmpty {
            Text(message)
              .font(AppChromeStyle.bodyFont(size: 11))
              .foregroundStyle(AppChromeStyle.secondaryText)
              // A failed Git run's reason is only useful whole.
              .lineLimit(row.item.gitRunID == nil ? 1 : 3)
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
    .onHover { isHovered = $0 }
    .accessibilityIdentifier("pane-attention-row-\(row.item.id)")
    .pointingHandCursor()
  }
}
