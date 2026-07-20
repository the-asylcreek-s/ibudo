import Foundation
import IbudoAppShell
import IbudoCore

enum BrowserPaneNavigationRequest: Equatable {
  case load(URL)
  case emptyNewPane(URL)
  case externalHandoff(URL)
}

struct BrowserPaneViewModel: Equatable {
  private(set) var request: PaneContentRenderRequest
  private(set) var context: BrowserPaneContext
  var addressText: String
  private(set) var validationMessage: String?
  private let searchEngine: BrowserSearchEngine
  private var lastContextAddress: String

  init(
    request: PaneContentRenderRequest,
    searchEngine: BrowserSearchEngine = .default
  ) {
    self.request = request
    self.searchEngine = searchEngine
    context = request.paneContent.browserContext ?? BrowserPaneContext()
    let address = context.currentURL?.absoluteString ?? ""
    addressText = address
    lastContextAddress = address
  }

  var title: String {
    BrowserPaneTitleResolver.title(
      userTitleOverride: request.paneContent.titleOverride,
      context: context,
      fallbackPaneTitle: request.title
    )
  }

  var statusMessage: String? {
    validationMessage ?? context.lastError?.message
  }

  var shouldFocusAddressFieldWhenPaneReceivesKeyboardFocus: Bool {
    request.isKeyboardFocused && context.currentURL == nil
  }

  mutating func update(request: PaneContentRenderRequest) {
    self.request = request
    context = request.paneContent.browserContext ?? BrowserPaneContext()
    let address = context.currentURL?.absoluteString ?? ""
    if addressText == lastContextAddress {
      addressText = address
    }
    lastContextAddress = address
  }

  mutating func submitAddress(
    navigate: (BrowserPaneNavigationRequest) -> Void
  ) {
    let trimmedAddress = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
    let result = BrowserNavigationInputResolver.resolve(
      trimmedAddress,
      searchEngine: searchEngine,
      isEmptyNewPane: trimmedAddress == "about:blank"
    )

    switch result {
    case .embeddedLoad(let url, _):
      accept(url: url)
      navigate(.load(url))
    case .emptyNewPane:
      guard let url = URL(string: "about:blank") else {
        reject("Browser address is invalid.")
        return
      }
      accept(url: url)
      navigate(.emptyNewPane(url))
    case .externalHandoff(let url, _):
      accept(url: url)
      navigate(.externalHandoff(url))
    case .denied(let reason):
      reject(message(for: reason))
    }
  }

  private mutating func accept(url: URL) {
    validationMessage = nil
    addressText = url.absoluteString
    lastContextAddress = url.absoluteString
  }

  private mutating func reject(_ message: String) {
    validationMessage = String(message.prefix(BrowserPaneError.maximumMessageLength))
  }

  private func message(for reason: BrowserURLDenialReason) -> String {
    switch reason {
    case .empty:
      return "Enter a URL."
    case .searchTerm:
      return "Search is unavailable."
    case .searchQueryTooLong:
      return "Search query is too long."
    case .searchUnavailable:
      return "Search is unavailable."
    case .relativePath:
      return "Local paths are not supported."
    case .localFile:
      return "Local file URLs are not supported."
    case .unsafeScheme:
      return "This URL scheme is blocked."
    case .internalScheme:
      return "Internal Ibudo URLs are blocked."
    case .unsupportedScheme:
      return "This URL scheme is not supported."
    case .malformed:
      return "Enter a valid URL."
    case .aboutBlankRequiresEmptyPane:
      return "about:blank is only available as an empty browser pane."
    }
  }
}
