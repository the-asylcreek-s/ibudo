import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore

@MainActor
struct GitHubBrowserHandoff {
  typealias EmbeddedOpen = @MainActor (URL, WorkspaceTabID) -> Bool

  let destination: WebLinkDestination
  let externalOpen: @MainActor (BrowserExternalOpenRequest) -> BrowserExternalOpenResult
  let embeddedOpen: EmbeddedOpen

  func open(
    url: URL, repositoryID: GitHubRepositoryID, workspaceTabID: WorkspaceTabID,
    destination explicitDestination: WebLinkDestination? = nil
  ) -> GitActionResult {
    guard Self.isValid(url, repositoryID: repositoryID) else {
      return .unavailable(Self.invalidURL())
    }
    return handOff(url, to: explicitDestination ?? destination, workspaceTabID: workspaceTabID)
  }

  /// CI services report checks on their own hosts, so any web link may open.
  func openCheckLink(_ url: URL, workspaceTabID: WorkspaceTabID) -> GitActionResult {
    guard Self.isWebLink(url) else { return .unavailable(Self.invalidURL()) }
    return handOff(url, to: destination, workspaceTabID: workspaceTabID)
  }

  private func handOff(
    _ url: URL, to destination: WebLinkDestination, workspaceTabID: WorkspaceTabID
  ) -> GitActionResult {
    switch destination {
    case .systemBrowser:
      let request = BrowserExternalOpenRequest(
        url: url, source: .action("github.open_pull_request"), disposition: .systemBrowser)
      guard externalOpen(request) == .accepted else {
        return .failed(Self.openDeclined())
      }
    case .embeddedBrowser:
      guard embeddedOpen(url, workspaceTabID) else {
        return .failed(Self.openDeclined())
      }
    }
    return .succeeded
  }

  func copy(
    url: URL, repositoryID: GitHubRepositoryID,
    copyToPasteboard: @Sendable (String) -> Bool
  ) -> GitActionResult {
    guard Self.isValid(url, repositoryID: repositoryID) else {
      return .unavailable(Self.invalidURL())
    }
    guard copyToPasteboard(url.absoluteString) else {
      return .failed(Self.copyFailed())
    }
    return .succeeded
  }

  static func diagnosticURL(_ url: URL) -> URL? {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return nil
    }
    components.query = nil
    components.fragment = nil
    return components.url
  }

  static func invalidURL() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The pull request URL does not match its GitHub repository host.",
      diagnosticCode: "github_pull_request_url_invalid")
  }

  static func openDeclined() -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: "The pull request could not be opened.",
      diagnostic: ActionDispatchDiagnostic(
        actionID: "github.open_pull_request", domain: .github, severity: .error,
        recovery: .retryable, message: "The pull request could not be opened.",
        diagnosticCode: "github_browser_open_declined"))
  }

  static func copyFailed() -> ActionDispatchFailure {
    ActionDispatchFailure(
      message: "The pull request URL could not be copied.",
      diagnostic: ActionDispatchDiagnostic(
        actionID: "github.copy_pull_request_url", domain: .github, severity: .error,
        recovery: .retryable, message: "The pull request URL could not be copied.",
        diagnosticCode: "github_pull_request_url_copy_failed"))
  }

  private static func isValid(_ url: URL, repositoryID: GitHubRepositoryID) -> Bool {
    isWebLink(url) && url.host?.lowercased() == repositoryID.host
  }

  private static func isWebLink(_ url: URL) -> Bool {
    let scheme = url.scheme?.lowercased()
    return (scheme == "http" || scheme == "https") && url.host != nil
  }
}
