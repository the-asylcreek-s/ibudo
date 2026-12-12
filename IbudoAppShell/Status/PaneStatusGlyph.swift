import IbudoCore
import SwiftUI

/// The mark a pane status draws in the inbox and the workspace switcher. It has the same shapes
/// as the tab glyph; the colours come from the theme.
struct PaneStatusGlyph: View {
  let indicator: PaneStatusIndicator
  var size: CGFloat = 12

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack { mark }
      .chromeAnimation(value: indicator)
  }

  @ViewBuilder
  private var mark: some View {
    switch indicator {
    case .spinner:
      Spinner(size: size, color: IbudoTheme.accent, isAnimated: !reduceMotion)
    case .ring(let percent, let tone):
      let width = ringWidth
      ZStack {
        Circle().stroke(tone.color.opacity(0.20), lineWidth: width)
        Circle()
          .trim(from: 0, to: CGFloat(min(max(percent, 0), 100)) / 100)
          .stroke(tone.color, style: StrokeStyle(lineWidth: width, lineCap: .butt))
          .rotationEffect(.degrees(-90))
      }
      .frame(width: size, height: size)
    case .failed:
      Image(systemName: "xmark")
        .font(.system(size: size * 0.9, weight: .bold))
        .foregroundStyle(IbudoTheme.error)
        .frame(width: size, height: size)
        .transition(.scale(scale: 0.5).combined(with: .opacity))
    case .done:
      Image(systemName: "checkmark")
        .font(.system(size: size * 0.9, weight: .bold))
        .foregroundStyle(IbudoTheme.success)
        .frame(width: size, height: size)
        .transition(.scale(scale: 0.5).combined(with: .opacity))
    case .needsYou:
      Circle()
        .fill(IbudoTheme.warning)
        .frame(width: size * 0.62, height: size * 0.62)
        .frame(width: size, height: size)
        .transition(.scale(scale: 0.5).combined(with: .opacity))
    }
  }

  private var ringWidth: CGFloat { max(1.6, size * 0.14) }

  private struct Spinner: View {
    let size: CGFloat
    let color: Color
    let isAnimated: Bool

    var body: some View {
      if isAnimated {
        TimelineView(.animation) { context in
          let time = context.date.timeIntervalSinceReferenceDate
          arc(angle: (time.truncatingRemainder(dividingBy: 0.9) / 0.9) * 360)
        }
      } else {
        arc(angle: 0)
      }
    }

    private func arc(angle: Double) -> some View {
      let width = max(1.6, size * 0.14)
      return ZStack {
        Circle().stroke(color.opacity(0.20), lineWidth: width)
        Circle()
          .trim(from: 0, to: 0.28)
          .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
          .rotationEffect(.degrees(angle))
      }
      .frame(width: size, height: size)
    }
  }
}
