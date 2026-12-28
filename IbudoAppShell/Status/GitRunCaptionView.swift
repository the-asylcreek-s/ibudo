import IbudoCore
import SwiftUI

/// "Fetching origin…", then "✓ Fetched origin", beside the bell in both bottom bars.
struct GitRunCaptionView: View {
  static let identifier = "status-git-run-caption"

  let caption: GitRunStore.Caption
  /// The docked bar has no ring around the bell, so the words carry the spinner.
  var showsSpinner = false

  var body: some View {
    HStack(spacing: 6) {
      if showsSpinner || caption.level != .working {
        PaneStatusGlyph(indicator: caption.level.indicator, size: 10)
      }
      Text(caption.text)
        .lineLimit(1)
        .truncationMode(.middle)
        .contentTransition(.opacity)
    }
    .font(AppChromeStyle.labelFont(size: 11))
    .foregroundStyle(AppChromeStyle.primaryText)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(Self.identifier)
  }
}

/// The ring that turns around the floating bell while a Git run is going.
struct GitRunRing: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.animation(paused: reduceMotion)) { context in
      let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9)
      ZStack {
        Circle().stroke(IbudoTheme.accent.opacity(0.2), lineWidth: 2)
        Circle()
          .trim(from: 0, to: 0.28)
          .stroke(IbudoTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
          .rotationEffect(.degrees(reduceMotion ? 0 : turn / 0.9 * 360))
      }
    }
    .allowsHitTesting(false)
  }
}
