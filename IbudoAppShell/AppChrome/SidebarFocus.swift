import Observation
import SwiftUI

/// Bridges `workspace_tab.focus_sidebar` to the shell, which knows what has the keyboard.
@MainActor
@Observable
public final class SidebarFocusRequest {
  public private(set) var count = 0

  public init() {}

  public func send() {
    count += 1
  }
}

extension EnvironmentValues {
  @Entry var sidebarTakesKeyboard = false
}

extension View {
  /// Marks what gets the keyboard when the sidebar is asked to take it.
  func sidebarKeyboardTarget(_ isTarget: Bool = true) -> some View {
    modifier(SidebarKeyboardTarget(isTarget: isTarget))
  }
}

private struct SidebarKeyboardTarget: ViewModifier {
  let isTarget: Bool
  @Environment(\.sidebarTakesKeyboard) private var takesKeyboard
  @FocusState private var isFocused: Bool

  func body(content: Content) -> some View {
    content
      .focused($isFocused)
      // `initial`: the panel can appear after the request.
      .onChange(of: isTarget && takesKeyboard, initial: true) { _, takes in
        if takes { isFocused = true }
      }
  }
}
