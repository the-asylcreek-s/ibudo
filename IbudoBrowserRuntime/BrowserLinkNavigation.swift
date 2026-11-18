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
  private let allowedURLs = NSMapTable<WKNavigation, NSURL>(
    keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
  private var lastUnidentifiedURL: URL?

  private var pendingInitialURL: URL?

  func recordAllowedURL(_ url: URL, for navigation: WKNavigation?, isInitial: Bool = false) {
    if let navigation {
      allowedURLs.setObject(url as NSURL, forKey: navigation)
    } else if isInitial || latest == nil {
      pendingInitialURL = url
    } else {
      lastUnidentifiedURL = url
    }
  }

  func previousURL(for navigation: WKNavigation?) -> URL? {
    if let navigation {
      return allowedURLs.object(forKey: navigation) as URL?
    }
    return latest == nil ? nil : lastUnidentifiedURL
  }

  func contains(_ navigation: WKNavigation?) -> Bool {
    if let navigation {
      return started.contains(navigation)
    }
    // Without an action identity, a new click can look like a redirect.
    return latest != nil
  }

  func start(_ navigation: WKNavigation, isCurrent: Bool, initialURL: URL? = nil) {
    started.add(navigation)
    if isCurrent {
      latest = navigation
      // A superseded load can fail between the new action and its provisional start.
      lastUnidentifiedURL = pendingInitialURL ?? initialURL
      pendingInitialURL = nil
    }
  }

  func end(_ navigation: WKNavigation?) {
    guard let navigation else { return }
    started.remove(navigation)
    allowedURLs.removeObject(forKey: navigation)
    if latest === navigation {
      latest = nil
      lastUnidentifiedURL = nil
    }
  }

  func reset() {
    started.removeAllObjects()
    allowedURLs.removeAllObjects()
    lastUnidentifiedURL = nil
    latest = nil
    pendingInitialURL = nil
  }
}

enum BrowserRedirectConfirmation {
  static func isRequired(
    destination: URL,
    previousURL: URL?,
    sourceHost: String?,
    isInitialBrowserNavigation: Bool,
    isDirectLink: Bool
  ) -> Bool {
    guard !isInitialBrowserNavigation, !isDirectLink,
      destination.scheme?.lowercased() == "https",
      let destinationHost = destination.host, !destinationHost.isEmpty,
      let previousHost = previousURL?.host ?? sourceHost, !previousHost.isEmpty
    else { return false }
    return previousHost.caseInsensitiveCompare(destinationHost) != .orderedSame
  }
}
