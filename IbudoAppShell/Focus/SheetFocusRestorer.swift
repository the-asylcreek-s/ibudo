import AppKit
import IbudoCommands
import IbudoCore

/// SwiftUI sheets, confirmation dialogs and alerts end with the window as its own first responder,
/// so the keyboard reaches nothing (IBD-704). This restores the focus captured when a sheet began,
/// unless something took the keyboard back first: a modal coordinator finishing its own claim, or
/// the user.
@MainActor
public final class SheetFocusRestorer {
  private let coordinator: FocusTransitionCoordinator
  private let actionContext: @MainActor () -> ActionContextSnapshot
  // A forwarded workspace's panes live outside the coordinator's stores; true when one took focus.
  private let focusForwardedWorkspace: @MainActor () -> Bool
  private var handle: FocusRestorationHandle?
  private var openSheets = 0
  private var observers: [NSObjectProtocol] = []

  public init(
    window: NSWindow,
    coordinator: FocusTransitionCoordinator,
    actionContext: @escaping @MainActor () -> ActionContextSnapshot,
    focusForwardedWorkspace: @escaping @MainActor () -> Bool = { false }
  ) {
    self.coordinator = coordinator
    self.actionContext = actionContext
    self.focusForwardedWorkspace = focusForwardedWorkspace
    let center = NotificationCenter.default
    observers = [
      center.addObserver(
        forName: NSWindow.willBeginSheetNotification, object: window, queue: .main
      ) { [weak self, weak window] _ in
        MainActor.assumeIsolated { self?.sheetWillBegin(in: window) }
      },
      center.addObserver(
        forName: NSWindow.didEndSheetNotification, object: window, queue: .main
      ) { [weak self, weak window] _ in
        MainActor.assumeIsolated { self?.sheetDidEnd(in: window) }
      },
    ]
  }

  isolated deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
  }

  private func sheetWillBegin(in window: NSWindow?) {
    openSheets += 1
    // A sheet that follows another keeps the focus captured before the first one.
    guard handle == nil, let window else { return }
    handle = coordinator.beginRestorableFocusClaim(
      owner: .modal, window: window, actionContext: actionContext(), reason: .sheetDismissed)
  }

  private func sheetDidEnd(in window: NSWindow?) {
    openSheets = max(0, openSheets - 1)
    guard let handle else { return }
    // Runs after the sheet's completion handler, which may restore focus itself.
    DispatchQueue.main.async { [weak self, weak window] in
      guard let self, self.handle == handle, self.openSheets == 0 else { return }
      self.handle = nil
      if let window, window.firstResponder === window || window.firstResponder == nil {
        if self.focusForwardedWorkspace() {
          self.coordinator.cancelRestorableFocusClaim(handle, reason: .sheetDismissed)
        } else {
          self.coordinator.finishRestorableFocusClaim(handle, reason: .sheetDismissed)
        }
      } else {
        self.coordinator.cancelRestorableFocusClaim(handle, reason: .sheetDismissed)
      }
    }
  }
}
