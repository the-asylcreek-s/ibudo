import AppKit
import SwiftUI

/// Shared timings for chrome animations. Every entry point honours Reduce Motion.
public enum ChromeMotion {
  public static let quick = Animation.easeOut(duration: 0.15)
  public static let standard = Animation.easeInOut(duration: 0.2)
  public static let sidebarDuration: CFTimeInterval = 0.22
  /// Selection markers that slide between items (workspace tabs, floating bar).
  public static let selectionSpring = Animation.spring(response: 0.42, dampingFraction: 0.72)

  public static var reducesMotion: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  /// Fades a view in and out without animating the surrounding layout.
  public static var fade: AnyTransition {
    reducesMotion ? .identity : .opacity.animation(quick)
  }

  /// Small marks (badges, status glyphs) that pop in and out.
  public static var pop: AnyTransition {
    reducesMotion ? .identity : .scale(scale: 0.5).combined(with: .opacity).animation(quick)
  }

  /// `withAnimation` that runs the change instantly when Reduce Motion is on.
  public static func animate<Result>(
    _ animation: Animation = quick, _ body: () throws -> Result
  ) rethrows -> Result {
    if reducesMotion { return try body() }
    return try withAnimation(animation, body)
  }
}

extension EnvironmentValues {
  /// False turns off `chromeAnimation` and `chromeOpacity` animations below this view.
  @Entry var chromeAnimates = true
}

private struct ChromeAnimationModifier<Value: Equatable>: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.chromeAnimates) private var animates
  let animation: Animation
  let value: Value

  func body(content: Content) -> some View {
    content.animation(reduceMotion || !animates ? nil : animation, value: value)
      // Bonsplit disables animations across pane content; chrome inside panes opts back in. Only
      // this subtree is affected, and Bonsplit's own disable sits closer to the terminal surfaces,
      // so Metal-backed views still never animate.
      .transaction { $0.disablesAnimations = false }
  }
}

private struct ChromeOpacityModifier: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.chromeAnimates) private var animates
  let opacity: Double

  func body(content: Content) -> some View {
    content.animation(reduceMotion || !animates ? nil : ChromeMotion.quick) { $0.opacity(opacity) }
      .transaction { $0.disablesAnimations = false }
  }
}

extension View {
  /// Opacity whose changes fade; nothing else in the view animates with it.
  public func chromeOpacity(_ opacity: Double) -> some View {
    modifier(ChromeOpacityModifier(opacity: opacity))
  }

  /// `.animation(_:value:)` that is skipped when Reduce Motion is on.
  public func chromeAnimation<Value: Equatable>(
    _ animation: Animation = ChromeMotion.quick, value: Value
  ) -> some View {
    modifier(ChromeAnimationModifier(animation: animation, value: value))
  }

  /// Chevron that rotates from right (collapsed) to down (expanded).
  public func disclosureRotation(_ isExpanded: Bool) -> some View {
    rotationEffect(.degrees(isExpanded ? 90 : 0))
      .chromeAnimation(value: isExpanded)
  }
}

/// Fades content in when it appears, for views whose space must appear at once (it reflows panes).
struct FadeInOnAppear: ViewModifier {
  @State private var isShown = false

  func body(content: Content) -> some View {
    content
      .opacity(isShown || ChromeMotion.reducesMotion ? 1 : 0)
      .onAppear {
        ChromeMotion.animate(.easeOut(duration: 0.3)) { isShown = true }
      }
  }
}
