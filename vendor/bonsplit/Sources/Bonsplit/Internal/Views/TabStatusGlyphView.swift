import SwiftUI

/// Status mark drawn in a tab's icon slot.
struct TabStatusGlyphView: View {
  let glyph: TabStatusGlyph
  let size: CGFloat
  let appearance: BonsplitConfiguration.Appearance

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack { mark }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: glyph)
  }

  @ViewBuilder
  private var mark: some View {
    switch glyph {
    case .spinner:
      TabLoadingSpinner(
        size: size, color: TabBarColors.statusTone(.accent, for: appearance),
        isAnimated: !reduceMotion)
    case .ring(let percent, let tone):
      let width = TabLoadingSpinner.ringWidth(size)
      let color = TabBarColors.statusTone(tone, for: appearance)
      ZStack {
        Circle().stroke(color.opacity(0.20), lineWidth: width)
        Circle()
          .trim(from: 0, to: CGFloat(min(max(percent, 0), 100)) / 100)
          .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .butt))
          .rotationEffect(.degrees(-90))
      }
      .frame(width: size, height: size)
    case .failed:
      Image(systemName: "xmark")
        .font(.system(size: size * 0.9, weight: .bold))
        .foregroundStyle(TabBarColors.statusTone(.error, for: appearance))
        .transition(pop)
    case .done:
      Image(systemName: "checkmark")
        .font(.system(size: size * 0.9, weight: .bold))
        .foregroundStyle(TabBarColors.statusTone(.success, for: appearance))
        .transition(pop)
    case .needsYou:
      Circle()
        .fill(TabBarColors.statusTone(.warning, for: appearance))
        .frame(width: size * 0.62, height: size * 0.62)
        .frame(width: size, height: size)
        .transition(pop)
    }
  }

  /// Marks that need the user's eye pop in; the spinner and ring stay put.
  private var pop: AnyTransition { .scale(scale: 0.5).combined(with: .opacity) }
}
