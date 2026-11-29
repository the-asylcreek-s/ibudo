import AppKit

@MainActor
public enum AppShellTitleRenamePrompt {
  public static func title(for subject: String, currentTitle: String) -> String? {
    let alert = NSAlert()
    alert.messageText = "Rename \(subject)"
    alert.informativeText = "Enter a \(subject.lowercased()) title."
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(string: currentTitle)
    field.font = IbudoTheme.uiFont(size: 12)
    field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
    alert.accessoryView = field
    guard alert.runModal() == .alertFirstButtonReturn else {
      return nil
    }
    let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    return title.isEmpty ? nil : title
  }
}
