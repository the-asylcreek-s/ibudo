import Foundation
import Testing
import GhosttyKit
@testable import GhosttyTerminal

struct TerminalExternalURLPolicyTests {
  @MainActor @Test func consumesInvalidOpenActionsWithoutFallback() {
    let bridge = TerminalCallbackBridge()
    for text in ["", "https://", "\ninvalid"] {
      text.withCString { pointer in
        var action = ghostty_action_s()
        action.tag = GHOSTTY_ACTION_OPEN_URL
        action.action.open_url.url = pointer
        action.action.open_url.len = UInt(text.utf8.count)
        #expect(terminalDispatchAction(action, to: bridge))
      }
    }
  }

  @Test(arguments: ["https://example.com/path?q=1", "HTTP://example.com", "mailto:user@example.com"])
  func opensWebAndMailDirectly(text: String) throws {
    let url = try #require(TerminalExternalURLPolicy.validatedURL(text))
    #expect(!TerminalExternalURLPolicy.requiresConfirmation(url))
  }

  @Test(arguments: ["file:///etc/passwd", "ssh://host", "custom:command", "javascript:alert(1)"])
  func requiresConfirmationForOtherSchemes(text: String) throws {
    let url = try #require(TerminalExternalURLPolicy.validatedURL(text))
    #expect(TerminalExternalURLPolicy.requiresConfirmation(url))
  }

  @Test(arguments: ["/etc/passwd", "/Users/me/My Notes/todo.md"])
  func treatsAbsolutePathsAsConfirmedFiles(text: String) throws {
    let url = try #require(TerminalExternalURLPolicy.validatedURL(text))
    #expect(url.isFileURL && url.path == text)
    #expect(TerminalExternalURLPolicy.requiresConfirmation(url))
  }

  @Test(arguments: ["", "example.com", "/etc/\npasswd", "https://", "https:example.com", "mailto:",
    "https://example.com/\ncommand", "https://example.com/\u{0}", "https://example.com/%zz", " https://example.com"])
  func rejectsMalformedURLs(text: String) {
    #expect(TerminalExternalURLPolicy.validatedURL(text) == nil)
  }
}
