import Foundation
import Testing

@testable import IbudoTerminalRuntime

struct TerminalExternalURLPolicyTests {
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
