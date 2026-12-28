import IbudoCore
import SwiftUI

/// "Fetching origin…", then "✓ Fetched origin", beside the bell in both bottom bars.
struct BellWordsView: View {
  static let identifier = "status-bell-words"
  static var maxWidth: CGFloat { IbudoTheme.scaled(340) }

  let words: BellStore.Words
  /// The docked bar has no ring around the bell, so the words carry the spinner.
  var showsSpinner = false

  var body: some View {
    HStack(spacing: 6) {
      if showsSpinner || words.level != .working {
        PaneStatusGlyph(indicator: words.level.indicator, size: 10)
      }
      Text(words.text)
        .lineLimit(words.wraps ? 3 : 1)
        .truncationMode(.middle)
        .contentTransition(.opacity)
    }
    .font(AppChromeStyle.labelFont(size: 11))
    .foregroundStyle(AppChromeStyle.primaryText)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(Self.identifier)
  }
}

/// The words in their own glass, so a sentence can wrap over the panes instead of being cut.
struct BellWordsBubble: View {
  let words: BellStore.Words
  var showsSpinner = false

  var body: some View {
    BellWordsView(words: words, showsSpinner: showsSpinner)
      .padding(.horizontal, 10)
      .padding(.vertical, words.wraps ? 6 : 0)
      .frame(minHeight: IbudoTheme.scaled(24))
      .glassEffect(
        .regular,
        in: words.wraps
          ? AnyShape(RoundedRectangle(cornerRadius: IbudoTheme.scaled(12))) : AnyShape(Capsule())
      )
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// The content's own width up to `maximum`, or less where there is less room. `frame(maxWidth:)`
/// would take all of it from the tab strip.
struct BellWordsWidthCap: Layout {
  let maximum: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    let width = min(content.sizeThatFits(.unspecified).width, maximum, proposal.width ?? maximum)
    return content.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
  }
}

/// The ring that turns around the floating bell while something is running.
struct BellRing: View {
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
