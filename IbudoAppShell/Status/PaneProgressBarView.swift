import IbudoCore
import SwiftUI

extension PaneStatusTone {
  @MainActor var color: Color {
    switch self {
    case .accent: IbudoTheme.accent
    case .warning: IbudoTheme.warning
    case .error: IbudoTheme.error
    case .success: IbudoTheme.success
    }
  }
}

/// 2px bar along the top of a pane, shown only while a percent is known. Modelled on Ghostty's
/// SurfaceProgressBar, minus the bouncing indeterminate bar.
struct PaneProgressBarView: View {
  let paneID: PaneContentID
  var store: PaneStatusStore = .shared

  var body: some View {
    // Bonsplit disables animations across pane content to protect the Metal surface;
    // the bar is plain SwiftUI, so it opts back in.
    ZStack { bar }
      .transaction { $0.disablesAnimations = false }
  }

  @ViewBuilder
  private var bar: some View {
    if let bar = store.status(for: paneID).bar {
      GeometryReader { geometry in
        Rectangle()
          .fill(bar.tone.color)
          .frame(
            width: geometry.size.width * CGFloat(bar.percent) / 100, height: geometry.size.height
          )
          .chromeAnimation(.easeInOut(duration: 0.2), value: bar.percent)
          .chromeAnimation(.easeInOut(duration: 0.2), value: bar.tone)
      }
      .frame(height: 2)
      .transition(ChromeMotion.fade)
      .clipped()
      .allowsHitTesting(false)
      .accessibilityElement(children: .ignore)
      .accessibilityAddTraits(.updatesFrequently)
      .accessibilityLabel(accessibilityLabel(bar.tone))
      .accessibilityValue("\(bar.percent) percent complete")
    }
  }

  private func accessibilityLabel(_ tone: PaneStatusTone) -> String {
    switch tone {
    case .error: "Terminal progress - Error"
    case .warning: "Terminal progress - Paused"
    case .accent: "Terminal progress"
    case .success: "Terminal progress - Done"
    }
  }
}
