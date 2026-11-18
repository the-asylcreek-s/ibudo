import Foundation
import IbudoCore

public enum BrowserExternalNavigationDisposition: Equatable, Sendable {
  case scriptedPopup
  case newWindow
  case externalScheme
  case systemBrowser
}

public enum BrowserExternalOpenSource: Hashable, Sendable {
  case browserPane(PaneContentID)
  case action(ActionID)
}

public struct BrowserExternalOpenRequest: Equatable, Sendable {
  public var url: URL
  public var source: BrowserExternalOpenSource
  public var disposition: BrowserExternalNavigationDisposition

  public init(
    url: URL,
    source: BrowserExternalOpenSource,
    disposition: BrowserExternalNavigationDisposition
  ) {
    self.url = url
    self.source = source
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

  private let redirectConfirmer: @MainActor (URL, BrowserExternalOpenSource) -> Bool

  public static let declining = BrowserExternalNavigationPolicy { _ in .declined }

  public init(
    externalOpener: @escaping @MainActor (BrowserExternalOpenRequest) -> BrowserExternalOpenResult
  ) {
    self.init(externalOpener: externalOpener, confirmInPlaceRedirect: { _, _ in false })
  }

  public init(
    externalOpener: @escaping @MainActor (BrowserExternalOpenRequest) -> BrowserExternalOpenResult,
    confirmInPlaceRedirect: @escaping @MainActor (URL, BrowserExternalOpenSource) -> Bool
  ) {
    self.externalOpener = externalOpener
    redirectConfirmer = confirmInPlaceRedirect
  }

  func confirmInPlaceRedirect(_ url: URL, source: BrowserExternalOpenSource) -> Bool {
    redirectConfirmer(url, source)
  }

  public func decideNavigation(
    url: URL?,
    opensNewWindow: Bool,
    isMainFrame: Bool,
    isUserActivated: Bool = false,
    source: BrowserExternalOpenSource
  ) -> BrowserNavigationDecision {
    guard let url else {
      return .deny
    }

    let result = BrowserURLPolicy.resolve(
      url.absoluteString,
      isEmptyNewPane: url.absoluteString == "about:blank"
    )
    if opensNewWindow {
      guard isUserActivated || result.isExternalHandoff else { return .deny }
      return decideNewWindow(url: url, source: source)
    }
    if !isMainFrame {
      return result.isExternalHandoff
        ? decideExternalScheme(url: url, source: source) : .allow
    }

    switch result {
    case .embeddedLoad:
      return .allow
    case .emptyNewPane:
      return isMainFrame ? .allow : .deny
    case .externalHandoff:
      return decideExternalScheme(url: url, source: source)
    case .denied:
      return .deny
    }
  }

  public func decideScriptedPopup(url _: URL?) -> BrowserNavigationDecision {
    .deny
  }

  public func decideNewWindow(
    url: URL,
    source: BrowserExternalOpenSource
  ) -> BrowserNavigationDecision {
    switch BrowserURLPolicy.resolve(
      url.absoluteString,
      isEmptyNewPane: url.absoluteString == "about:blank"
    ) {
    case .embeddedLoad(let normalizedURL, _):
      return handoff(url: normalizedURL, source: source, disposition: .newWindow)
    case .externalHandoff(let externalURL, _):
      return handoff(url: externalURL, source: source, disposition: .newWindow)
    case .emptyNewPane, .denied:
      return .deny
    }
  }

  public func decideExternalScheme(
    url: URL,
    source: BrowserExternalOpenSource
  ) -> BrowserNavigationDecision {
    handoff(url: url, source: source, disposition: .externalScheme)
  }

  private func handoff(
    url: URL,
    source: BrowserExternalOpenSource,
    disposition: BrowserExternalNavigationDisposition
  ) -> BrowserNavigationDecision {
    switch externalOpener(
      BrowserExternalOpenRequest(url: url, source: source, disposition: disposition)
    ) {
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
