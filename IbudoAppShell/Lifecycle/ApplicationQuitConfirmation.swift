import AppKit

@MainActor
public enum ApplicationQuitConfirmation {
  public static func confirm() -> Bool {
    confirm(message: "Terminal sessions are still open. Quitting may interrupt running commands.")
  }

  public static func confirm(message: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = "Quit ibùdó?"
    alert.informativeText = message
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Cancel")
    let quitButton = alert.addButton(withTitle: "Quit")
    quitButton.hasDestructiveAction = true
    quitButton.keyEquivalent = ""
    return alert.runModal() == .alertSecondButtonReturn
  }
}
