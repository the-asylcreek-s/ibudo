import Foundation
import IbudoCore

public enum BrowserExternalNavigationDisposition: Equatable, Sendable {
  case scriptedPopup
  case newWindow
  case externalScheme
}

public struct BrowserExternalOpenRequest: Equatable, Sendable {
  public var url: URL
  public var disposition: BrowserExternalNavigationDisposition

  public init(url: URL, disposition: BrowserExternalNavigationDisposition) {
    self.url = url
    self.disposition = disposition
  }
}
public enum BrowserExternalOpenResult: Equatable, Sendable {
  case accepted
  case declined
}

public enum BrowserNavigationDecision: Equatable, Sendable {
  case allow
  case deny
  case externalHandoffAccepted
  case externalHandoffDeclined
}

@MainActor
public struct BrowserExternalNavigationPolicy: @unchecked Sendable {
  private let externalOpener: @MainActor (BrowserExternalOpenRequest) -> BrowserExternalOpenResult

  public static let declining = BrowserExternalNavigationPolicy { _ in .declined }

  public init(
    externalOpener: @escaping @MainActor (BrowserExternalOpenRequest) -> BrowserExternalOpenResult
  ) {
    self.externalOpener = externalOpener
  }

  public func decideNavigation(
    url: URL?,
    opensNewWindow: Bool,
    isMainFrame: Bool
  ) -> BrowserNavigationDecision {
    if !isMainFrame && !opensNewWindow {
      return .allow
    }

    guard let url else {
      return .deny
    }

    if opensNewWindow {
      return decideNewWindow(url: url)
    }

    let result = BrowserURLPolicy.resolve(
      url.absoluteString,
      isEmptyNewPane: url.absoluteString == "about:blank"
    )
    switch result {
    case .embeddedLoad:
      return .allow
    case .emptyNewPane:
      return isMainFrame ? .allow : .deny
    case .externalHandoff:
      return decideExternalScheme(url: url)
    case .denied:
      return .deny
    }
  }

  public func decideScriptedPopup(url _: URL?) -> BrowserNavigationDecision {
    .deny
  }

  public func decideNewWindow(url: URL) -> BrowserNavigationDecision {
    switch BrowserURLPolicy.resolve(
      url.absoluteString,
      isEmptyNewPane: url.absoluteString == "about:blank"
    ) {
    case .embeddedLoad(let normalizedURL, _):
      return handoff(url: normalizedURL, disposition: .newWindow)
    case .externalHandoff(let externalURL, _):
      return handoff(url: externalURL, disposition: .newWindow)
    case .emptyNewPane, .denied:
      return .deny
    }
  }

  public func decideExternalScheme(url: URL) -> BrowserNavigationDecision {
    handoff(url: url, disposition: .externalScheme)
  }

  private func handoff(
    url: URL,
    disposition: BrowserExternalNavigationDisposition
  ) -> BrowserNavigationDecision {
    switch externalOpener(BrowserExternalOpenRequest(url: url, disposition: disposition)) {
    case .accepted:
      .externalHandoffAccepted
    case .declined:
      .externalHandoffDeclined
    }
  }
}

public enum BrowserPermissionKind: Equatable, Sendable {
  case camera
  case microphone
  case geolocation
  case notification
  case filePicker
  case other(String)
}

public enum BrowserPermissionDecision: Equatable, Sendable {
  case deny
}

public enum BrowserPermissionPolicy {
  public static func decision(for _: BrowserPermissionKind) -> BrowserPermissionDecision {
    .deny
  }
}
