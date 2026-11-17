import Foundation
#if canImport(AppKit) && !canImport(UIKit)
import AppKit
#endif

enum TerminalExternalURLPolicy {
    static func validatedURL(_ text: String) -> URL? {
        guard !text.isEmpty,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        // Ghostty resolves clicked paths and its written screen files to absolute paths.
        if text.hasPrefix("/") { return URL(fileURLWithPath: text) }
        guard !text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) })
        else { return nil }
        let url: URL?
        if #available(macOS 14, iOS 17, *) {
            url = URL(string: text, encodingInvalidCharacters: false)
        } else {
            // Older Foundation repairs malformed URLs. Refuse those repairs.
            url = URL(string: text).flatMap { $0.absoluteString == text ? $0 : nil }
        }
        guard let url, let scheme = url.scheme, !scheme.isEmpty else { return nil }
        switch scheme.lowercased() {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else { return nil }
        case "mailto":
            guard !url.path.isEmpty else { return nil }
        default: break
        }
        return url
    }

    static func requiresConfirmation(_ url: URL) -> Bool {
        !["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
    }
}

@MainActor
func terminalOpenExternalURL(_ text: String, ghosttyFile: Bool = false) {
    guard let url = TerminalExternalURLPolicy.validatedURL(text) else { return }
    #if canImport(AppKit) && !canImport(UIKit)
        // Files Ghostty itself wrote for a user keybinding open without a prompt.
        if !ghosttyFile, TerminalExternalURLPolicy.requiresConfirmation(url) {
            let alert = NSAlert()
            alert.messageText = "Open this URL in another application?"
            alert.informativeText = text
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            alert.buttons.first?.keyEquivalent = ""
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        NSWorkspace.shared.open(url)
    #endif
}
