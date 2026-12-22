import AppKit

@MainActor
public enum ApplicationQuitConfirmation {
  public static func confirm() -> Bool {
    let alert = NSAlert()
    alert.messageText = "Quit ibùdó?"
    alert.informativeText =
      "Terminal sessions are still open. Quitting may interrupt running commands."
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Cancel")
    let quitButton = alert.addButton(withTitle: "Quit")
    quitButton.hasDestructiveAction = true
    quitButton.keyEquivalent = ""
    return alert.runModal() == .alertSecondButtonReturn
  }
}
