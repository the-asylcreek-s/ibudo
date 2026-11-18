import Foundation
import WebKit

enum BrowserLinkNavigation {
  static func replacementRequest(
    for request: URLRequest,
    navigationType: WKNavigationType,
    sourceURL: URL?,
    sourceIsMainFrame: Bool,
    targetIsMainFrame: Bool,
    shouldPerformDownload: Bool
  ) -> URLRequest? {
    guard navigationType == .linkActivated,
      sourceIsMainFrame, targetIsMainFrame, !shouldPerformDownload,
      request.httpMethod == "GET", request.httpBody == nil, request.httpBodyStream == nil,
      let url = request.url, url.scheme?.lowercased() == "https",
      url.user == nil, url.password == nil,
      let sourceHost = sourceURL?.host?.lowercased(), !sourceHost.isEmpty,
      let targetHost = url.host?.lowercased(), !targetHost.isEmpty,
      sourceHost != targetHost
    else {
      return nil
    }
    // The URL is the only input carried over from the page's request.
    return URLRequest(url: url)
  }
}

// A link's redirect can reach action policy before WebKit reports the redirect itself.
final class BrowserProvisionalNavigations {
  private let started = NSHashTable<WKNavigation>(
    options: [.weakMemory, .objectPointerPersonality])
  private weak var latest: WKNavigation?

  func contains(_ navigation: WKNavigation?) -> Bool {
    if let navigation {
      return started.contains(navigation)
    }
    // Without an action identity, a new click can look like a redirect.
    return latest != nil
  }

  func start(_ navigation: WKNavigation, isCurrent: Bool) {
    started.add(navigation)
    if isCurrent {
      latest = navigation
    }
  }

  func end(_ navigation: WKNavigation?) {
    guard let navigation else { return }
    started.remove(navigation)
    if latest === navigation {
      latest = nil
    }
  }

  func reset() {
    started.removeAllObjects()
    latest = nil
  }
}
